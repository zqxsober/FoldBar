import AppKit

// Login items can publish their icons after FoldBar's first scan. Coalesce changes
// into one final attempt, even if applications keep launching indefinitely.
@MainActor
final class NativeStartupRetry: NSObject {
    private let scheduler: AutoCollapseScheduler
    private let delay: TimeInterval
    private let deadline = ProcessInfo.processInfo.systemUptime + 30
    private var retry: (@MainActor () -> Void)?
    private var applications: NSKeyValueObservation?

    init(scheduler: AutoCollapseScheduler, delay: TimeInterval, window: NSWindow?,
         retry: @escaping @MainActor () -> Void) {
        self.scheduler = scheduler
        self.delay = delay
        self.retry = retry
        super.init()
        applications = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.layoutChanged() }
        }
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(layoutChanged(_:)),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        layoutChanged()
    }

    @objc func layoutChanged(_ notification: Notification? = nil) {
        guard retry != nil else { return }
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { return }
        scheduler.schedule(after: min(delay, remaining)) { [weak self] in
            guard let self else { return }
            let action = self.retry
            self.retry = nil
            action?()
        }
    }
}

@MainActor
final class StatusBarController: NSObject {
    private static let toggleName = "FoldBar.ToggleItem"
    private static let overflowSpacerName = "FoldBar.OverflowSpacerItem"
    private static let spacerName = "FoldBar.SpacerItem"
    private static let dividerLength: CGFloat = 10

    private let statusBar = NSStatusBar.system
    private let settings = SettingsStore()
    private let updates = UpdateChecker()
    private let scheduler = AutoCollapseScheduler()
    private var startupRetry: NativeStartupRetry?
    private let spacerFitter = SpacerFitter()
    private var native: NativeVisibility?
    private var nativeNotice: String?
    private let accessRecovery = NativeAccessRecovery()
    private var toggleItem: NSStatusItem?
    private var overflowSpacerItem: NSStatusItem?
    private var spacerItem: NSStatusItem?
    private var panel: SettingsPanelSession?
    private var displayLink: CADisplayLink?
    private var renderTransition: ((TimeInterval?) -> Void)?
    private var collapseProgress: CGFloat = 1
    private var needsRefit = false
    private(set) var isCollapsed = true

    override init() {
        super.init()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let upgraded = version.map { settings.recordLaunch(version: $0) } ?? false
        var missingAccess = false
        if settings.nativeHidingEnabled {
            nativeNotice = NativeVisibility.availabilityError { missingAccess = true }
            if nativeNotice == nil {
                native = NativeVisibility()
            } else if !missingAccess {
                settings.nativeHidingEnabled = false
            }
        }
        createStatusItems()
        if missingAccess {
            waitForNativeAccess()
            if upgraded {
                DispatchQueue.main.async { [weak self] in self?.showAccessPrompt(afterUpdate: true) }
            }
        }
        updates.start()
        if #available(macOS 26.0, *) {
            updateActivationObserver()
            NotificationCenter.default.addObserver(
                self, selector: #selector(layoutDidChange(_:)), name: NSApplication.didChangeScreenParametersNotification, object: nil
            )
        }
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    private func updateActivationObserver() {
        // Only the spacer depends on the width of the foreground application's menus.
        let center = NSWorkspace.shared.notificationCenter
        let name = NSWorkspace.didActivateApplicationNotification
        center.removeObserver(self, name: name, object: nil)
        if native == nil {
            center.addObserver(self, selector: #selector(layoutDidChange(_:)), name: name, object: nil)
        }
    }

    func resetPositions() {
        rebuildItems(reset: true)
    }

    func releaseNativeHiding() {
        accessRecovery.cancel()
        native?.expand()
    }

    private func rebuildItems(reset: Bool) {
        startupRetry = nil
        stopTransition()
        scheduler.cancel()
        native?.expand()
        spacerFitter.cancel()
        panel?.closeAndRelease()
        if let toggleItem { statusBar.removeStatusItem(toggleItem) }
        if let overflowSpacerItem { statusBar.removeStatusItem(overflowSpacerItem) }
        if let spacerItem { statusBar.removeStatusItem(spacerItem) }
        spacerItem = nil
        overflowSpacerItem = nil
        if reset {
            for name in [Self.toggleName, Self.overflowSpacerName, Self.spacerName] {
                UserDefaults.standard.removeObject(forKey: "NSStatusItem Preferred Position \(name)")
            }
        }

        createStatusItems()
    }

    private func createStatusItems() {
        let toggle = statusBar.statusItem(withLength: NSStatusItem.squareLength)
        toggle.autosaveName = NSStatusItem.AutosaveName(Self.toggleName)
        configureToggle(toggle)
        toggleItem = toggle

        if native != nil {
            // Read the layout only after the arrow has been placed on an unrestricted bar.
            let collapseOnLaunch = isCollapsed
            isCollapsed = false
            updateArrow()
            if collapseOnLaunch {
                scheduler.schedule(after: 0.4) { [weak self] in self?.transition(to: true, atLaunch: true) }
            } else {
                updateAutoCollapse()
            }
            return
        }

        if #available(macOS 26.0, *) {
            // Create the relay between the toggle and the user-facing divider.
            let overflowSpacer = statusBar.statusItem(withLength: 0)
            overflowSpacer.autosaveName = NSStatusItem.AutosaveName(Self.overflowSpacerName)
            overflowSpacerItem = overflowSpacer
        }

        let spacer = statusBar.statusItem(withLength: Self.dividerLength)
        spacer.autosaveName = NSStatusItem.AutosaveName(Self.spacerName)
        spacerItem = spacer

        applyState()
    }

    private func configureToggle(_ item: NSStatusItem) {
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.setAccessibilityLabel("FoldBar")
    }

    static func compactItemOrder(_ frames: [CGRect]) -> [Int]? {
        guard frames.count == 3, frames.allSatisfy({ !$0.isEmpty && $0.minX.isFinite && $0.maxX.isFinite }) else {
            return nil
        }
        let order = frames.indices.sorted { frames[$0].minX < frames[$1].minX }
        for (left, right) in zip(order, order.dropFirst()) {
            guard frames[left].maxX <= frames[right].minX,
                  frames[left].maxY > frames[right].minY, frames[right].maxY > frames[left].minY else {
                return nil
            }
        }
        return order
    }

    private func prepareCompactItems() -> Bool {
        guard let spacer = spacerItem, let overflow = overflowSpacerItem, let toggle = toggleItem else { return false }
        let items = [spacer, overflow, toggle]
        let frames = items.map { $0.button?.window?.frame ?? .zero }
        guard let order = Self.compactItemOrder(frames) else { return false }

        // MenuBarAgent can place the items in a different order from their creation.
        spacerItem = items[order[0]]
        overflowSpacerItem = items[order[1]]
        let rightmost = items[order[2]]
        guard rightmost !== toggle else { return true }
        toggle.button?.target = nil
        toggle.button?.action = nil
        toggle.button?.image = nil
        toggle.button?.toolTip = nil
        toggle.button?.setAccessibilityLabel(nil)
        toggle.button?.setAccessibilityValue(nil)
        toggle.length = Self.dividerLength
        toggleItem = rightmost
        rightmost.length = NSStatusItem.squareLength
        configureToggle(rightmost)
        updateArrow()
        // Re-measure after the new arrow has acquired its square width.
        return false
    }

    private func isSpacerLeftOfToggle() -> Bool {
        guard let toggle = toggleItem?.button?.window?.frame, !toggle.isEmpty,
              let item = spacerItem, item.length <= Self.dividerLength,
              let spacer = item.button?.window?.frame, !spacer.isEmpty,
              spacer.width >= item.length, spacer.width <= Self.dividerLength + 26 else { return true }
        return spacer.minX <= toggle.minX
    }

    private func applyState(fitCollapsedSpacer: Bool = true, fitFailed: Bool = false) {
        if !fitCollapsedSpacer { renderTransition?(nil) }
        stopTransition()
        if native != nil {
            updateArrow()
            updateAutoCollapse()
            return
        }
        guard let toggle = toggleItem?.button, let spacer = spacerItem else { return }
        if isCollapsed, fitCollapsedSpacer, spacer.length == 0 {
            // Give a divider-less spacer a measurable frame before checking its position.
            spacer.length = Self.dividerLength
        }
        let inverted = overflowSpacerItem == nil && isCollapsed && fitCollapsedSpacer && !isSpacerLeftOfToggle()
        if inverted || fitFailed {
            isCollapsed = false
        }

        if isCollapsed, fitCollapsedSpacer {
            spacer.button?.image = nil
            if #available(macOS 26.0, *) {
                fitSpacer()
            } else {
                spacer.length = 10_000
            }
        } else if !isCollapsed {
            spacerFitter.cancel()
            overflowSpacerItem?.length = 0
            overflowSpacerItem?.button?.image = nil
            spacer.button?.image = settings.showExpandedDivider ? StatusBarIconFactory.expandedDividerImage() : nil
            spacer.length = settings.showExpandedDivider ? Self.dividerLength : 0
        }
        updateArrow()
        if inverted || fitFailed {
            toggle.toolTip = "右键打开设置并重置菜单栏位置"
            scheduler.cancel()
        } else {
            updateAutoCollapse()
        }
    }

    private func updateArrow() {
        guard let toggle = toggleItem?.button else { return }
        collapseProgress = isCollapsed ? 1 : 0
        toggle.image = StatusBarIconFactory.arrowImage(style: settings.arrowStyle, isCollapsed: isCollapsed)
        toggle.setAccessibilityValue(isCollapsed ? "已折叠" : "已展开")
        toggle.toolTip = "左键折叠或展开，右键打开设置"
    }

    static func applySpacerLengths(
        _ relay: SpacerFitter.Relay, collapsed: Bool, fitted: (overflow: CGFloat, spacer: CGFloat), divider: CGFloat
    ) {
        // Each intermediate width moves every item to our left. Commit both endpoints together.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            if collapsed {
                relay.overflow.setLength(fitted.overflow)
                relay.spacer.setLength(fitted.spacer)
            } else {
                relay.spacer.setLength(divider)
                relay.overflow.setLength(0)
            }
        }
    }

    private func transition(to collapsed: Bool, atLaunch: Bool = false) {
        startupRetry = nil
        let reversing = displayLink != nil
        stopTransition()
        spacerFitter.cancel()
        scheduler.cancel()
        isCollapsed = collapsed
        if let native {
            transitionNative(native, to: collapsed, atLaunch: atLaunch)
            return
        }
        guard let widths = spacerFitter.fittedLengths, !collapsed || reversing || prepareCompactItems(),
              overflowSpacerItem != nil, let spacer = spacerItem,
              let button = toggleItem?.button, let screen = button.window?.screen else {
            applyState()
            return
        }

        let divider: CGFloat = settings.showExpandedDivider ? Self.dividerLength : 0
        let relay = makeRelay()
        spacer.button?.image = !collapsed && divider > 0 ? StatusBarIconFactory.expandedDividerImage() : nil
        Self.applySpacerLengths(relay, collapsed: collapsed, fitted: widths, divider: divider)
        animateArrow(button, on: screen, collapsed: collapsed) { [weak self] in
            guard let self else { return }
            if collapsed {
                if self.needsRefit {
                    self.fitSpacer(refitting: true)
                } else {
                    self.spacerFitter.validateRestoredLengths(relay)
                }
            } else {
                self.updateAutoCollapse()
            }
        }
    }

    private func waitForNativeAccess() {
        accessRecovery.start(available: { AXIsProcessTrusted() && NativeVisibility.availabilityError() == nil }) { [weak self] in
            guard let self, self.settings.nativeHidingEnabled, self.native == nil else { return }
            self.nativeNotice = nil
            self.switchMode(nativeEnabled: true, preserveCollapse: true)
        }
    }

    private func setNativeHiding(_ enabled: Bool) {
        if enabled {
            var missingAccess = false
            if let reason = NativeVisibility.availabilityError(onMissingAccess: { missingAccess = true }) {
                nativeNotice = reason
                if missingAccess {
                    settings.nativeHidingEnabled = true
                    waitForNativeAccess()
                    showAccessPrompt()
                }
                return
            }
        }
        nativeNotice = nil
        switchMode(nativeEnabled: enabled)
    }

    private func showAccessPrompt(afterUpdate: Bool = false) {
        guard settings.nativeHidingEnabled, NativeVisibility.availabilityError() != nil else { return }
        // A system prompt can dismiss the transient SwiftUI panel before its notice is read.
        panel?.closeAndRelease()
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = afterUpdate ? "FoldBar 已更新，请重新授权原生隐藏" : "原生隐藏需要辅助功能授权"
        alert.informativeText = """
        当前使用基础模式。授权后将自动恢复原生隐藏，无需重启或重新打开开关。

        FoldBar 用这项权限读取菜单栏图标的位置。整机授权允许控制 Mac 和所有 App、访问所有数据。请仅向可信版本授权，也可以继续使用免授权的基础模式。

        在「隐私与安全 → \(NativeVisibility.accessPaneName)」中查看 FoldBar。列表里没有时，点「＋」添加 /Applications/FoldBar.app。若已开启但未生效，请移除旧记录并重新添加。
        """
        alert.addButton(withTitle: "前往授权")
        alert.addButton(withTitle: "稍后处理").keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if !NativeVisibility.requestAccess() {
            let fallback = NSAlert()
            fallback.messageText = "请手动打开系统设置"
            fallback.informativeText = alert.informativeText
            fallback.runModal()
        }
    }

    private func switchMode(nativeEnabled: Bool, preserveCollapse: Bool = false, waitingForAccess: Bool = false) {
        accessRecovery.cancel()
        native?.expand()
        native = nativeEnabled ? NativeVisibility() : nil
        if #available(macOS 26.0, *) { updateActivationObserver() }
        if !waitingForAccess { settings.nativeHidingEnabled = nativeEnabled }
        if !preserveCollapse { isCollapsed = false }
        rebuildItems(reset: false)
    }

    private func nativeCollapseMissed(atLaunch: Bool) {
        isCollapsed = false
        updateArrow()
        guard atLaunch, settings.autoCollapseEnabled, panel == nil else { return }
        startupRetry = NativeStartupRetry(
            scheduler: scheduler, delay: settings.autoCollapseSeconds, window: toggleItem?.button?.window
        ) { [weak self] in
            self?.transition(to: true)
        }
    }

    private func transitionNative(_ engine: NativeVisibility, to collapsed: Bool, atLaunch: Bool) {
        nativeNotice = nil
        guard collapsed else {
            engine.showIcons { [weak self] in
                guard let window = self?.toggleItem?.button?.window,
                      window.occlusionState.contains(.visible) else { return nil }
                guard let screen = window.screen else { return nil }
                return (window.frame.midX, NativeVisibility.menuBarFrame(for: screen))
            }
            finishNativeTransition()
            return
        }
        guard let window = toggleItem?.button?.window, let screen = window.screen, !window.frame.isEmpty,
              window.occlusionState.contains(.visible) else {
            nativeCollapseMissed(atLaunch: atLaunch)
            return
        }
        engine.collapse(at: window.frame.midX, menuBar: NativeVisibility.menuBarFrame(for: screen),
                        checkOverflow: screen.safeAreaInsets.top > 0) { [weak self, weak engine] result in
            guard let self, let engine else { return }
            switch result {
            case .allow:
                self.finishNativeTransition()
                // If macOS also removed our arrow, immediately restore the unrestricted bar.
                engine.afterLayoutSettles { [weak self] in
                    guard let self, self.toggleItem?.button?.window?.occlusionState.contains(.visible) != true else { return }
                    self.nativeNotice = "系统未保留 FoldBar 箭头，已切回基础模式。"
                    self.switchMode(nativeEnabled: false)
                }
            case .empty:
                self.nativeCollapseMissed(atLaunch: atLaunch)
                guard self.startupRetry == nil else { return }
                self.nativeNotice = "未找到可隐藏的应用，请按住 ⌘ 将应用图标拖到箭头左侧。"
                self.toggleItem?.button?.toolTip = self.nativeNotice
            case .fallback:
                var missingAccess = false
                self.nativeNotice = NativeVisibility.availabilityError { missingAccess = true }
                    ?? "原生隐藏不可用，或右侧有无法保留的应用，已切回基础模式。"
                self.switchMode(nativeEnabled: false, waitingForAccess: missingAccess)
                if missingAccess { self.waitForNativeAccess() }
                self.transition(to: true)
            }
        }
    }

    private func finishNativeTransition() {
        guard let button = toggleItem?.button, let screen = button.window?.screen else {
            native?.expand()
            isCollapsed = false
            updateArrow()
            return
        }
        button.toolTip = "左键折叠或展开，右键打开设置"
        animateArrow(button, on: screen, collapsed: isCollapsed, completion: { [weak self] in
            self?.updateAutoCollapse()
        })
    }

    private func animateArrow(
        _ button: NSStatusBarButton, on screen: NSScreen, collapsed: Bool,
        completion: @escaping () -> Void
    ) {
        let style = settings.arrowStyle
        let start = collapseProgress
        let end: CGFloat = collapsed ? 1 : 0
        button.setAccessibilityValue(collapsed ? "已折叠" : "已展开")
        let startTime = CACurrentMediaTime()
        let duration = 0.16 * max(0.35, abs(end - start))
        renderTransition = { [weak self] timestamp in
            guard let self else { return }
            let fraction = timestamp.map { min(1, max(0, ($0 - startTime) / duration)) } ?? 1
            let eased = fraction * fraction * (3 - 2 * fraction)
            let progress = start + (end - start) * eased
            self.collapseProgress = progress
            button.image = StatusBarIconFactory.arrowImage(style: style, collapseProgress: progress)
            guard fraction == 1 else { return }
            self.stopTransition()
            completion()
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || start == end {
            renderTransition?(nil)
            return
        }
        let link = screen.displayLink(target: self, selector: #selector(advanceTransition(_:)))
        displayLink = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func advanceTransition(_ link: CADisplayLink) {
        guard link === displayLink else { return }
        renderTransition?(link.targetTimestamp)
    }

    private func stopTransition() {
        displayLink?.invalidate()
        displayLink = nil
        renderTransition = nil
    }

    @objc private nonisolated func layoutDidChange(_ notification: Notification) {
        let screenChanged = notification.name == NSApplication.didChangeScreenParametersNotification
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.native != nil {
                guard screenChanged else { return }
                if let retry = self.startupRetry {
                    retry.layoutChanged()
                } else {
                    self.transition(to: false)
                }
                return
            }
            guard self.isCollapsed, self.displayLink == nil else {
                self.needsRefit = true
                if screenChanged { self.renderTransition?(nil) }
                return
            }
            self.fitSpacer(refitting: true)
        }
    }

    private func makeRelay() -> SpacerFitter.Relay {
        SpacerFitter.Relay(
            overflow: makeStage(\.overflowSpacerItem, anchoredTo: \.toggleItem),
            spacer: makeStage(\.spacerItem, anchoredTo: \.overflowSpacerItem),
            prepare: { [weak self] in self?.prepareCompactItems() ?? false },
            onFailure: { [weak self] in self?.applyState(fitFailed: true) }
        )
    }

    private func fitSpacer(refitting: Bool = false) {
        guard let overflow = overflowSpacerItem, let spacer = spacerItem else { return }
        needsRefit = false
        let relay = makeRelay()
        if refitting, overflow.length > Self.dividerLength,
           let toggleFrame = toggleItem?.button?.window?.frame,
           let overflowFrame = overflow.button?.window?.frame,
           let outer = relay.spacer.readLayout(), overflowFrame.minX < toggleFrame.minX,
           outer.spacerFrame.minX < overflowFrame.minX || outer.acceptsRestored(spacer.length, anchorExpanded: true) {
            spacerFitter.refit(relay, overflowLength: overflow.length, spacerLength: spacer.length)
        } else {
            overflow.length = Self.dividerLength
            spacer.length = Self.dividerLength
            spacerFitter.fit(relay)
        }
    }

    private func makeStage(
        _ item: KeyPath<StatusBarController, NSStatusItem?>,
        anchoredTo anchor: KeyPath<StatusBarController, NSStatusItem?>
    ) -> SpacerFitter.Stage {
        SpacerFitter.Stage(
            readLayout: { [weak self] in
                guard let self, let anchorFrame = self[keyPath: anchor]?.button?.window?.frame, !anchorFrame.isEmpty,
                      let screen = self.toggleItem?.button?.window?.screen else { return nil }
                return SpacerFitter.Layout(
                    spacerFrame: self[keyPath: item]?.button?.window?.frame ?? .zero, anchorFrame: anchorFrame,
                    screenFrame: screen.frame, auxiliaryTopRightArea: screen.auxiliaryTopRightArea,
                    isOccluded: self[keyPath: item]?.button?.window?.occlusionState.contains(.visible) == false
                )
            },
            setLength: { [weak self] length in
                guard let item = self?[keyPath: item], item.length != length else { return }
                item.length = length
            }
        )
    }

    private func updateAutoCollapse() {
        guard !isCollapsed, panel == nil, settings.autoCollapseEnabled else {
            scheduler.cancel()
            return
        }
        scheduler.schedule(after: settings.autoCollapseSeconds) { [weak self] in
            self?.transition(to: true)
        }
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.modifierFlags.contains(.command) == true {
            return
        }
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            openSettings(anchoredTo: sender)
        } else {
            panel?.closeAndRelease()
            transition(to: !isCollapsed)
        }
    }

    private func openSettings(anchoredTo button: NSStatusBarButton) {
        if let panel {
            panel.closeAndRelease()
            return
        }
        guard let window = button.window else { return }
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        startupRetry = nil
        scheduler.cancel()
        do {
            panel = try SettingsPanelSession(
                anchorRect: anchor, notice: nativeNotice, waitingForAccess: native == nil && settings.nativeHidingEnabled,
                receive: { [weak self] message in self?.handleSettings(message) },
                onClose: { [weak self] in
                    self?.panel = nil
                    self?.updateAutoCollapse()
                }
            )
        } catch {
            updateAutoCollapse()
            NSLog("FoldBar: %@", error.localizedDescription)
            NSSound.beep()
        }
    }

    private func handleSettings(_ message: SettingsPanelSession.Message) {
        switch message {
        case let .preferences(autoCollapse, seconds, arrow, divider):
            if settings.apply(autoCollapse: autoCollapse, seconds: seconds, arrow: arrow, divider: divider) {
                applyState(fitCollapsedSpacer: false)
            }
        case .reset:
            DispatchQueue.main.async { [weak self] in self?.resetPositions() }
        case .native(let enabled):
            setNativeHiding(enabled)
        case .menuBarSettings:
            panel?.closeAndRelease()
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")!)
        case .checkForUpdates:
            panel?.closeAndRelease()
            updates.check(manually: true)
        case .quit:
            NSApp.terminate(nil)
        }
    }
}

@MainActor
final class NativeAccessRecovery {
    private let scheduler: AutoCollapseScheduler

    init(scheduler: AutoCollapseScheduler = AutoCollapseScheduler()) {
        self.scheduler = scheduler
    }

    // Back off after two minutes if the user defers authorization.
    func start(attempt: Int = 0, available: @escaping @MainActor () -> Bool,
               restore: @escaping @MainActor () -> Void) {
        scheduler.schedule(after: attempt < 60 ? 2 : 15) { [weak self] in
            guard let self else { return }
            if available() {
                restore()
            } else {
                self.start(attempt: attempt + 1, available: available, restore: restore)
            }
        }
    }

    func cancel() {
        scheduler.cancel()
    }
}
