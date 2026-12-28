import AppKit
import ApplicationServices

@MainActor
protocol MenuRestriction: AnyObject {
    func activate(_ bundles: [String], completion: @escaping (Bool) -> Void)
    func invalidate()
}

extension FBVisibility: MenuRestriction {}

@MainActor
final class NativeVisibility {
    enum Plan: Equatable {
        case empty
        case fallback
        case allow([String])
    }

    struct App: Sendable {
        let id: String
        let pid: pid_t
        let url: URL
    }

    private var knownHidden: [pid_t: String] = [:]
    private var hiddenOrder: [App] = []
    private var dragMonitor: Any?
    private var restore: Task<Void, Never>?
    private var restriction: MenuRestriction?
    private var scan: Task<Void, Never>?
    private var timeout: DispatchWorkItem?

    static func availabilityError(onMissingAccess: () -> Void = {}) -> String? {
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27 else {
            return "折叠功能目前仅支持 macOS 27。"
        }
        guard isInstalled(Bundle.main.bundleURL) else {
            return "请将 FoldBar 放入 /Applications 并从该目录启动，避免折叠时箭头消失。"
        }
        guard FBVisibility.isSupported() else { return "当前系统的菜单栏接口不可用。" }
        return accessError(trusted: AXIsProcessTrusted(), onMissingAccess: onMissingAccess)
    }

    static var accessPaneName: String {
        if #available(macOS 27.3, *) { return "系统与App保护覆盖" }
        return "设备控制和数据访问"
    }

    static func accessError(trusted: Bool, onMissingAccess: () -> Void = {}) -> String? {
        guard !trusted else { return nil }
        onMissingAccess()
        return "请在「隐私与安全 → \(accessPaneName)」中允许 FoldBar。授权后将自动启用原生隐藏。"
    }

    static func requestAccess(
        prompt: (CFDictionary) -> Bool = { AXIsProcessTrustedWithOptions($0) },
        open: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) -> Bool {
        // The prompt is asynchronous and may not reappear. Always offer the settings pane.
        // The SDK imports kAXTrustedCheckOptionPrompt as mutable global state.
        _ = prompt(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        return open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    nonisolated static func isInstalled(_ url: URL) -> Bool {
        url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix("/Applications/")
    }

    // Keep ambiguous and split groups visible. The system applies the list per bundle.
    nonisolated static func plan(_ apps: [(App, [CGFloat]?)], boundary: CGFloat, ownID: String,
                                 knownHidden: [pid_t: String] = [:]) -> Plan {
        var visible: Set<String> = [ownID]
        var hidden = Set<String>()
        for (app, positions) in apps {
            if app.id == ownID || app.id.hasPrefix("com.apple.") {
                visible.insert(app.id)
            } else if positions?.isEmpty != false, knownHidden[app.pid] == app.id {
                // Overflow can remove an item's AX children until the next layout.
                hidden.insert(app.id)
            } else if let positions, !positions.isEmpty, positions.allSatisfy({ $0.isFinite && $0 < boundary }) {
                hidden.insert(app.id)
            } else {
                // Resolve symlinks only for apps with an item that must remain visible.
                if let positions, !positions.isEmpty, !isInstalled(app.url) { return .fallback }
                visible.insert(app.id)
            }
        }
        return hidden.isSubset(of: visible) ? .empty : .allow(visible.sorted())
    }

    // Convert AppKit's bottom-left origin to the global top-left coordinates used by AX.
    nonisolated static func menuBarFrame(screen: CGRect, primaryTop: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: screen.minX, y: primaryTop - screen.maxY, width: screen.width, height: height)
    }

    static func menuBarFrame(for screen: NSScreen) -> CGRect {
        menuBarFrame(screen: screen.frame, primaryTop: NSScreen.screens[0].frame.maxY,
                     height: max(screen.safeAreaInsets.top, NSStatusBar.system.thickness) + 5)
    }

    func collapse(at boundary: CGFloat, menuBar: CGRect, checkOverflow: Bool,
                  completion: @escaping @MainActor (Plan) -> Void) {
        guard let ownID = Bundle.main.bundleIdentifier, Self.availabilityError() == nil else {
            completion(.fallback)
            return
        }
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> App? in
            guard let id = app.bundleIdentifier, id != ownID, let url = app.bundleURL,
                  url.pathExtension == "app", !app.isTerminated else { return nil }
            return App(id: id, pid: app.processIdentifier, url: url)
        }
        let previous = knownHidden
        begin(with: FBVisibility(), read: { [weak self] in
            let snapshot = await Self.scanPositions(apps) { Self.positions(pid: $0, in: menuBar) }
            guard !Task.isCancelled else { return .empty }
            let plan = Self.plan(snapshot, boundary: boundary, ownID: ownID, knownHidden: previous)
            if case .allow(let visible) = plan {
                await self?.remember(snapshot, visible: Set(visible))
            }
            return plan
        }) { [weak self] plan in
            completion(plan)
            guard let self, checkOverflow, case .allow(let visible) = plan else { return }
            self.afterLayoutSettles { [weak self] in
                self?.checkOverflow(apps, visible: visible, menuBar: menuBar, boundary: boundary,
                                    ownID: ownID, completion: completion)
            }
        }
    }

    // Only rescan allowed apps. Restricted items can report stale coordinates even when hidden.
    private func checkOverflow(_ apps: [App], visible: [String], menuBar: CGRect, boundary: CGFloat,
                               ownID: String, completion: @escaping @MainActor (Plan) -> Void) {
        let allowed = Set(visible)
        let candidates = apps.filter { allowed.contains($0.id) && !$0.id.hasPrefix("com.apple.") }
        scan = Task { [weak self] in
            let snapshot = await Self.scanPositions(candidates) { Self.positions(pid: $0, in: menuBar) }
            guard !Task.isCancelled, let self,
                  case .allow(let remaining) = Self.plan(snapshot, boundary: boundary, ownID: ownID) else { return }
            let removed = Set(candidates.map(\.id)).subtracting(remaining)
            guard !removed.isEmpty else { return }
            for app in candidates where removed.contains(app.id) { self.knownHidden[app.pid] = app.id }
            let corrected = Plan.allow(visible.filter { !removed.contains($0) })
            self.scan = nil
            self.begin(with: FBVisibility(), read: { corrected }, completion: completion)
        }
    }

    // AX workers finish in arbitrary order. Only single-icon apps have an unambiguous drag target.
    nonisolated static func orderedHiddenApps(_ snapshot: [(App, [CGFloat]?)], visible: Set<String>) -> [App] {
        snapshot.compactMap { app, positions -> (App, CGFloat)? in
            guard !visible.contains(app.id), let positions, positions.count == 1 else { return nil }
            return (app, positions[0])
        }.sorted { $0.1 < $1.1 }.map { $0.0 }
    }

    private func remember(_ snapshot: [(App, [CGFloat]?)], visible: Set<String>) {
        guard !Task.isCancelled else { return }
        knownHidden = [:]
        for (app, _) in snapshot where !visible.contains(app.id) { knownHidden[app.pid] = app.id }
        let order = Self.orderedHiddenApps(snapshot, visible: visible)
        // A transient system shuffle must not become the next reference order.
        if hiddenOrder.map(\.pid).sorted() != order.map(\.pid).sorted() {
            hiddenOrder = order
        }
    }

    nonisolated static func scanPositions<T: Sendable>(
        _ apps: [App], read: @escaping @Sendable (pid_t) -> [T]?
    ) async -> [(App, [T]?)] {
        await withTaskGroup(of: (App, [T]?).self) { group in
            var snapshot: [(App, [T]?)] = []
            snapshot.reserveCapacity(apps.count)
            // AX calls can block. Keep only a small number of workers and skip Apple processes.
            var pending = 0
            for app in apps {
                guard !Task.isCancelled else { break }
                if app.id.hasPrefix("com.apple.") {
                    snapshot.append((app, nil))
                    continue
                }
                if pending == 8, let result = await group.next() {
                    snapshot.append(result)
                    pending -= 1
                }
                group.addTask {
                    guard !Task.isCancelled else { return (app, nil) }
                    return autoreleasepool { (app, read(app.pid)) }
                }
                pending += 1
            }
            for await item in group { snapshot.append(item) }
            return snapshot
        }
    }

    // Position queries and path resolution use only the snapshot, never AppKit objects.
    func begin(with session: MenuRestriction, read: @escaping @Sendable () async -> Plan,
               completion: @escaping @MainActor (Plan) -> Void) {
        expand(keepingOrder: true)
        restriction = session
        let work = DispatchWorkItem { [weak self, weak session] in
            guard let self, let session, self.restriction === session else { return }
            self.expand()
            completion(.fallback)
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
        scan = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let plan = await read()
            guard let self, !Task.isCancelled, self.restriction === session else { return }
            self.scan = nil
            guard case .allow(let bundles) = plan else {
                self.expand()
                completion(plan)
                return
            }
            session.activate(bundles) { [weak self, weak session] success in
                guard let self, let session, self.restriction === session else { return }
                self.timeout?.cancel()
                self.timeout = nil
                if !success { self.expand() }
                completion(success ? plan : .fallback)
            }
        }
    }

    func afterLayoutSettles(_ check: @escaping @MainActor () -> Void) {
        guard let session = restriction else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self, weak session] in
            guard let self, let session, self.restriction === session else { return }
            check()
        }
    }

    // Restore from the right edge inward, re-reading the layout after each move.
    static func nextMove(current: [pid_t], desired: [pid_t]) -> (source: pid_t, target: pid_t)? {
        guard current.count == desired.count, Set(current) == Set(desired),
              let index = current.indices.last(where: { current[$0] != desired[$0] }) else { return nil }
        return (desired[index], current[index])
    }

    func showIcons(boundary: @escaping @MainActor () -> (edge: CGFloat, bar: CGRect)?) {
        let order = restriction == nil ? [] : hiddenOrder
        expand()
        guard !order.isEmpty else { return }
        hiddenOrder = order
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] event in
            guard event.modifierFlags.contains(.command),
                  event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()),
                  let layout = boundary(),
                  let eventPoint = event.cgEvent?.location, layout.bar.contains(eventPoint) else { return }
            self?.restore?.cancel()
            self?.hiddenOrder = []
            self?.knownHidden = [:]
        }
        guard order.count > 1 else { return }
        restore = Task {
            var previous: [pid_t] = []
            let started = ProcessInfo.processInfo.systemUptime
            for _ in 1..<order.count {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                let snapshot = await Self.scanPositions(order, read: Self.frames)
                guard !Task.isCancelled, let (edge, bar) = boundary(),
                      Self.canRestore(since: started) else { return }
                var icons: [pid_t: CGRect] = [:]
                for (app, frames) in snapshot {
                    guard let frames, frames.count == 1, let frame = frames.first,
                          frame.maxX <= edge, bar.contains(frame),
                          NSRunningApplication(processIdentifier: app.pid)?.bundleIdentifier == app.id else { return }
                    icons[app.pid] = frame
                }
                let current = icons.keys.sorted { icons[$0]!.midX < icons[$1]!.midX }
                guard current != previous,
                      let move = Self.nextMove(current: current, desired: order.map(\.pid)),
                      let from = icons[move.source], let to = icons[move.target],
                      from.maxX <= to.minX, abs(from.midY - to.midY) < 2 else { return }
                guard Self.hitTest(from, pid: move.source), Self.hitTest(to, pid: move.target),
                      Self.canRestore(since: started) else { return }
                previous = current
                Self.drag(from: from, after: to)
            }
        }
    }

    // Never post a drag to a stale position or an overlay covering the menu bar.
    private static func hitTest(_ frame: CGRect, pid: pid_t) -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.05)
        var element: AXUIElement?
        var owner: pid_t = 0
        var role: CFTypeRef?
        guard AXUIElementCopyElementAtPosition(system, Float(frame.midX), Float(frame.midY), &element) == .success,
              let element, AXUIElementGetPid(element, &owner) == .success, owner == pid else { return false }
        AXUIElementSetMessagingTimeout(element, 0.05)
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success
            && role as? String == kAXMenuBarItemRole
    }

    private static func canRestore(since start: TimeInterval) -> Bool {
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        return elapsed < 3 && NSEvent.pressedMouseButtons == 0 && !NSEvent.modifierFlags.contains(.command)
            && CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .leftMouseDragged) > elapsed
            && CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved) > elapsed
    }

    private static func drag(from source: CGRect, after target: CGRect) {
        let origin = CGPoint(x: source.midX, y: source.midY)
        let destination = CGPoint(x: target.maxX - 2, y: target.midY)
        guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                                 mouseCursorPosition: origin, mouseButton: .left),
              let drag = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged,
                                 mouseCursorPosition: destination, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp,
                               mouseCursorPosition: destination, mouseButton: .left) else { return }
        for event in [down, drag, up] {
            event.flags = .maskCommand
            event.post(tap: .cgSessionEventTap)
        }
    }

    func expand(keepingOrder: Bool = false) {
        if !keepingOrder { hiddenOrder = [] }
        restore?.cancel()
        restore = nil
        if let dragMonitor { NSEvent.removeMonitor(dragMonitor) }
        dragMonitor = nil
        timeout?.cancel()
        timeout = nil
        scan?.cancel()
        scan = nil
        let old = restriction
        restriction = nil
        old?.invalidate()
    }

    nonisolated private static func positions(pid: pid_t, in bar: CGRect) -> [CGFloat]? {
        guard let frames = frames(pid: pid), frames.allSatisfy({ bar.contains($0) }) else { return nil }
        return frames.map(\.midX)
    }

    nonisolated private static func frames(pid: pid_t) -> [CGRect]? {
        guard !Task.isCancelled else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, "AXExtrasMenuBar" as CFString, &bar) == .success,
              let bar, CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &value) == .success,
              let children = value as? [AXUIElement] else { return nil }
        var result: [CGRect] = []
        for child in children {
            var position: CFTypeRef?
            var size: CFTypeRef?
            var origin = CGPoint.zero
            var dimensions = CGSize.zero
            guard !Task.isCancelled,
                  AXUIElementCopyAttributeValue(child, kAXPositionAttribute as CFString, &position) == .success,
                  AXUIElementCopyAttributeValue(child, kAXSizeAttribute as CFString, &size) == .success,
                  let position, CFGetTypeID(position) == AXValueGetTypeID(),
                  let size, CFGetTypeID(size) == AXValueGetTypeID(),
                  AXValueGetValue(position as! AXValue, .cgPoint, &origin),
                  AXValueGetValue(size as! AXValue, .cgSize, &dimensions),
                  dimensions.width > 0, dimensions.height > 0 else { return nil }
            result.append(CGRect(origin: origin, size: dimensions))
        }
        return result
    }
}
