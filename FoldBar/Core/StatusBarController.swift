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
    private let statusBar = NSStatusBar.system
    private let settings = SettingsStore()
    private let updates = UpdateChecker()
    private let scheduler = AutoCollapseScheduler()
    private var startupRetry: NativeStartupRetry?
    private var native: NativeVisibility?
    private var nativeNotice: String?
    private var waitingForAccess = false
    private let accessRecovery = NativeAccessRecovery()
    private var toggleItem: NSStatusItem?
    private var panel: SettingsPanelSession?
    private var displayLink: CADisplayLink?
    private var renderTransition: ((TimeInterval?) -> Void)?
    private var collapseProgress: CGFloat = 1
    private(set) var isCollapsed = false

    override init() {
        super.init()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let launch = version.map { settings.recordLaunch(version: $0) } ?? .existing
        var missingAccess = false
        nativeNotice = NativeVisibility.availabilityError { missingAccess = true }
        let toggle = statusBar.statusItem(withLength: NSStatusItem.squareLength)
        toggle.autosaveName = NSStatusItem.AutosaveName(Self.toggleName)
        toggleItem = toggle
        configureToggle(toggle)
        if nativeNotice == nil {
            startHiding()
        } else {
            updateArrow()
        }
        if missingAccess {
            waitForNativeAccess()
            if launch != .existing {
                DispatchQueue.main.async { [weak self] in self?.showAccessPrompt(afterUpdate: launch == .upgrade) }
            }
        }
        updates.start()
        NotificationCenter.default.addObserver(
            self, selector: #selector(layoutDidChange(_:)), name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
    }

    private func startHiding() {
        waitingForAccess = false
        nativeNotice = nil
        native = NativeVisibility()
        panel?.closeAndRelease()
        updateArrow()
        scheduler.schedule(after: 0.4) { [weak self] in self?.transition(to: true, atLaunch: true) }
    }

    func releaseNativeHiding() {
        accessRecovery.cancel()
        native?.expand()
    }

    private func pauseHiding() {
        startupRetry = nil
        scheduler.cancel()
        stopTransition()
        native?.expand()
        native = nil
        isCollapsed = false
        updateArrow()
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

    private func updateArrow() {
        guard let toggle = toggleItem?.button else { return }
        collapseProgress = isCollapsed ? 1 : 0
        toggle.image = StatusBarIconFactory.arrowImage(style: settings.arrowStyle, isCollapsed: isCollapsed)
        toggle.setAccessibilityValue(isCollapsed ? "已折叠" : "已展开")
        toggle.toolTip = nativeNotice ?? "左键折叠或展开，右键打开设置"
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
        guard let native else { return }
        stopTransition()
        scheduler.cancel()
        isCollapsed = collapsed
        transitionNative(native, to: collapsed, atLaunch: atLaunch)
    }

    private func waitForNativeAccess() {
        waitingForAccess = true
        accessRecovery.start(available: { AXIsProcessTrusted() && NativeVisibility.availabilityError() == nil }) { [weak self] in
            guard let self, self.waitingForAccess, self.native == nil else { return }
            self.startHiding()
        }
    }

    private func showAccessPrompt(afterUpdate: Bool = false) {
        guard waitingForAccess, NativeVisibility.availabilityError() != nil else { return }
        panel?.closeAndRelease()
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = afterUpdate ? "FoldBar 已更新，请重新授权" : "折叠图标需要辅助功能授权"
        alert.informativeText = """
        当前已暂停折叠。授权后自动恢复，无需重启。

        FoldBar 用这项权限读取菜单栏图标的位置。整机授权允许控制 Mac 和所有 App、访问所有数据。请仅向可信版本授权。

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
                    self.nativeNotice = "系统未保留 FoldBar 箭头，已展开图标。点击箭头重试。"
                    self.pauseHiding()
                }
            case .empty:
                self.nativeCollapseMissed(atLaunch: atLaunch)
                guard self.startupRetry == nil else { return }
                self.nativeNotice = "未找到可隐藏的应用，请按住 ⌘ 将应用图标拖到箭头左侧。"
                self.toggleItem?.button?.toolTip = self.nativeNotice
            case .fallback:
                var missingAccess = false
                self.nativeNotice = NativeVisibility.availabilityError { missingAccess = true }
                    ?? "无法安全保留右侧图标，已暂停折叠。点击箭头重试。"
                self.pauseHiding()
                if missingAccess { self.waitForNativeAccess() }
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
        DispatchQueue.main.async { [weak self] in
            guard let self, self.native != nil else { return }
            if let retry = self.startupRetry {
                retry.layoutChanged()
            } else {
                self.transition(to: false)
            }
        }
    }

    private func updateAutoCollapse() {
        guard native != nil, !isCollapsed, panel == nil, settings.autoCollapseEnabled else {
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
            if native == nil {
                var missingAccess = false
                if let reason = NativeVisibility.availabilityError(onMissingAccess: { missingAccess = true }) {
                    nativeNotice = reason
                    if missingAccess {
                        if !waitingForAccess { waitForNativeAccess() }
                        showAccessPrompt()
                    } else {
                        openSettings(anchoredTo: sender)
                    }
                    return
                }
                accessRecovery.cancel()
                startHiding()
                return
            }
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
        let session = SettingsPanelSession(
            config: .init(anchorRect: anchor, updateAvailable: updates.updateAvailable,
                          notice: nativeNotice, waitingForAccess: waitingForAccess),
            receive: { [weak self] message in self?.handleSettings(message) },
            onClose: { [weak self] in
                self?.panel = nil
                self?.updateAutoCollapse()
            }
        )
        panel = session
        session.start()
    }

    private func handleSettings(_ message: SettingsPanelSession.Message) {
        switch message {
        case .ready: break
        case let .preferences(autoCollapse, seconds, arrow):
            if settings.apply(autoCollapse: autoCollapse, seconds: seconds, arrow: arrow) {
                stopTransition()
                updateArrow()
            }
        case .requestAccess:
            showAccessPrompt()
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
