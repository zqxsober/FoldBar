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

    private var restriction: MenuRestriction?
    private var scan: Task<Void, Never>?
    private var timeout: DispatchWorkItem?

    static func availabilityError(onMissingAccess: () -> Void = {}) -> String? {
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27 else {
            return "当前系统不支持原生隐藏。"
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
        return "请在「隐私与安全 → \(accessPaneName)」中允许 FoldBar，再重新开启原生隐藏。"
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
    nonisolated static func plan(_ apps: [(App, [CGFloat]?)], boundary: CGFloat, ownID: String) -> Plan {
        var visible: Set<String> = [ownID]
        var hidden = Set<String>()
        for (app, positions) in apps {
            if app.id == ownID || app.id.hasPrefix("com.apple.") {
                visible.insert(app.id)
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

    func collapse(at boundary: CGFloat, completion: @escaping @MainActor (Plan) -> Void) {
        guard let ownID = Bundle.main.bundleIdentifier, Self.availabilityError() == nil else {
            completion(.fallback)
            return
        }
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> App? in
            guard let id = app.bundleIdentifier, id != ownID, let url = app.bundleURL,
                  url.pathExtension == "app", !app.isTerminated else { return nil }
            return App(id: id, pid: app.processIdentifier, url: url)
        }
        begin(with: FBVisibility(), read: {
            let snapshot = await Self.scanPositions(apps, read: Self.positions)
            guard !Task.isCancelled else { return .empty }
            return Self.plan(snapshot, boundary: boundary, ownID: ownID)
        }, completion: completion)
    }

    nonisolated static func scanPositions(
        _ apps: [App], read: @escaping @Sendable (pid_t) -> [CGFloat]?
    ) async -> [(App, [CGFloat]?)] {
        await withTaskGroup(of: (App, [CGFloat]?).self) { group in
            var snapshot: [(App, [CGFloat]?)] = []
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
        expand()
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

    func expand() {
        timeout?.cancel()
        timeout = nil
        scan?.cancel()
        scan = nil
        let old = restriction
        restriction = nil
        old?.invalidate()
    }

    nonisolated private static func positions(pid: pid_t) -> [CGFloat]? {
        guard !Task.isCancelled else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, "AXExtrasMenuBar" as CFString, &bar) == .success,
              let bar, CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &value) == .success,
              let children = value as? [AXUIElement] else { return nil }
        var result: [CGFloat] = []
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
            result.append(origin.x + dimensions.width / 2)
        }
        return result
    }
}
