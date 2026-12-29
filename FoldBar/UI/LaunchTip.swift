import AppKit

// Host the popover in a short-lived child process so AppKit's Liquid Glass,
// Metal, SwiftUI, CoreText, and app-icon caches never stay resident in the main daemon.
@MainActor
final class LaunchTip {
    enum Kind: String {
        case guide, started, reopened, restored

        var title: String {
            switch self {
            case .guide, .started: "FoldBar 已启动"
            case .reopened: "FoldBar 正在运行"
            case .restored: "FoldBar 已恢复运行"
            }
        }

        var duration: TimeInterval { self == .guide ? 8 : 3 }

        static func startup(login: Bool, needsGuide: Bool, recovered: Bool) -> Kind? {
            guard !login else { return nil }
            if needsGuide { return .guide }
            return recovered ? .restored : .started
        }
    }

    static let argument = "--foldbar-tip"
    private static let readyLine = "ready"

    static var isTipProcess: Bool {
        CommandLine.arguments.dropFirst().first == argument
    }

    private var session: Session?

    func show(_ kind: Kind, on button: NSStatusBarButton, notice: String? = nil,
              onShown: (@MainActor () -> Void)? = nil) {
        guard let window = button.window, window.isVisible, window.frame.height > 0,
              NSApp.modalWindow == nil else { return }
        let anchorRect = window.convertToScreen(button.convert(button.bounds, to: nil))
        show(kind, anchorRect: anchorRect, notice: notice, onShown: onShown)
    }

    func show(_ kind: Kind, anchorRect: CGRect, notice: String? = nil, timeoutSeconds: Double = 3,
              launch: (Process) throws -> Void = { try $0.run() },
              onShown: (@MainActor () -> Void)? = nil) {
        dismiss()
        let next = Session(kind: kind, anchorRect: anchorRect, notice: notice, onShown: onShown) { [weak self] closed in
            if self?.session === closed { self?.session = nil }
        }
        session = next
        next.start(timeoutSeconds: timeoutSeconds, launch: launch)
    }

    func dismiss() {
        let current = session
        session = nil
        current?.close()
    }

    var isChildReady: Bool { session?.isChildReady == true }

    static func showChildTip() throws -> Presenter {
        guard CommandLine.arguments.count == 5,
              let kind = Kind(rawValue: CommandLine.arguments[2]),
              let parent = NSRunningApplication(processIdentifier: getppid())?.executableURL,
              parent.resolvingSymlinksInPath() == Bundle.main.executableURL?.resolvingSymlinksInPath() else {
            throw CocoaError(.executableNotLoadable)
        }
        let anchorRect = NSRectFromString(CommandLine.arguments[3])
        guard anchorRect.width > 0, anchorRect.height > 0,
              anchorRect.minX.isFinite, anchorRect.minY.isFinite else {
            throw CocoaError(.executableNotLoadable)
        }
        let rawNotice = CommandLine.arguments[4]
        let presenter = Presenter(onDismiss: { NSApp.terminate(nil) })
        // EOF also occurs if the parent dismisses the tip, crashes, or is force-quit.
        FileHandle.standardInput.readabilityHandler = { [weak presenter] input in
            guard input.availableData.isEmpty else { return }
            input.readabilityHandler = nil
            DispatchQueue.main.async { [weak presenter] in presenter?.dismiss() }
        }
        guard presenter.show(kind, anchorRect: anchorRect, notice: rawNotice.isEmpty ? nil : rawNotice) else {
            FileHandle.standardInput.readabilityHandler = nil
            throw CocoaError(.executableNotLoadable)
        }
        try FileHandle.standardOutput.write(contentsOf: Data((readyLine + "\n").utf8))
        return presenter
    }

    @MainActor
    private final class Session {
        private enum State { case starting, ready, closed }

        private let process = Process()
        private let lifetime = Pipe()
        private let timeout = AutoCollapseScheduler()
        private let kind: Kind
        private let anchorRect: CGRect
        private let notice: String?
        private var onShown: (@MainActor () -> Void)?
        private let onClose: @MainActor (Session) -> Void
        private var state = State.starting
        var isChildReady: Bool { state == .ready }

        init(kind: Kind, anchorRect: CGRect, notice: String?,
             onShown: (@MainActor () -> Void)?, onClose: @escaping @MainActor (Session) -> Void) {
            self.kind = kind
            self.anchorRect = anchorRect
            self.notice = notice
            self.onShown = onShown
            self.onClose = onClose
        }

        func start(timeoutSeconds: Double, launch: (Process) throws -> Void) {
            let events = Pipe()
            process.executableURL = Bundle.main.executableURL?.resolvingSymlinksInPath()
            process.arguments = [LaunchTip.argument, kind.rawValue, NSStringFromRect(anchorRect), notice ?? ""]
            process.standardInput = lifetime
            process.standardOutput = events
            do {
                try launch(process)
            } catch {
                NSLog("FoldBar: launch tip failed: %@", error.localizedDescription)
                close()
                return
            }
            timeout.schedule(after: timeoutSeconds) { [weak self] in
                guard let self, self.state == .starting else { return }
                NSLog("FoldBar: launch tip timed out")
                self.close()
            }
            let output = events.fileHandleForReading
            Task { [weak self] in
                defer { try? output.close() }
                do {
                    for try await line in output.bytes.lines {
                        guard let self, self.state == .starting else { continue }
                        if line == LaunchTip.readyLine {
                            self.state = .ready
                            self.timeout.cancel()
                            let shown = self.onShown
                            self.onShown = nil
                            shown?()
                        }
                    }
                } catch {
                    NSLog("FoldBar: launch tip connection failed: %@", error.localizedDescription)
                }
                self?.close()
            }
        }

        func close() {
            guard state != .closed else { return }
            let previous = state
            state = .closed
            onShown = nil
            timeout.cancel()
            try? lifetime.fileHandleForWriting.close()
            if previous == .starting && process.isRunning { process.terminate() }
            onClose(self)
        }
    }

    @MainActor
    final class Presenter: NSObject, NSPopoverDelegate {
        private let timer = AutoCollapseScheduler()
        private let onDismiss: @MainActor () -> Void
        private var anchor: AnchorPanel?
        private var popover: NSPopover?
        private var highlight: CALayer?
        private var outsideClickMonitor: Any?
        private var dismissed = false

        init(onDismiss: @escaping @MainActor () -> Void = {}) {
            self.onDismiss = onDismiss
        }

        @discardableResult
        func show(_ kind: Kind, anchorRect: CGRect, notice: String? = nil) -> Bool {
            let panel = AnchorPanel(
                contentRect: anchorRect,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .statusBar
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            panel.setFrame(anchorRect, display: false)
            panel.orderFrontRegardless()
            guard let host = panel.contentView else {
                panel.orderOut(nil)
                return false
            }
            anchor = panel

            let view = NSViewController()
            view.view = content(kind, notice: notice)
            let tip = NSPopover()
            tip.contentViewController = view
            tip.behavior = .transient
            tip.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            tip.delegate = self
            popover = tip
            tip.show(relativeTo: host.bounds, of: host, preferredEdge: .minY)
            guard tip.isShown else {
                dismiss()
                return false
            }
            pulse(host, animated: tip.animates)
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let frame = self.popover?.contentViewController?.view.window?.frame,
                       frame.contains(NSEvent.mouseLocation) {
                        return
                    }
                    self.dismiss()
                }
            }
            timer.schedule(after: kind.duration) { [weak self] in self?.dismiss() }
            return true
        }

        @objc func dismiss() {
            guard !dismissed else { return }
            dismissed = true
            timer.cancel()
            if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
            outsideClickMonitor = nil
            highlight?.removeFromSuperlayer()
            highlight = nil
            popover?.delegate = nil
            popover?.close()
            popover = nil
            anchor?.orderOut(nil)
            anchor = nil
            onDismiss()
        }

        func popoverDidClose(_ notification: Notification) {
            guard let closed = notification.object as? NSPopover, closed === popover else { return }
            popover = nil
            dismiss()
        }

        private func pulse(_ host: NSView, animated: Bool) {
            host.wantsLayer = true
            let layer = CALayer()
            layer.frame = host.bounds.insetBy(dx: 1, dy: 2)
            layer.cornerRadius = 6
            layer.backgroundColor = NSColor.systemBlue.cgColor
            layer.opacity = 0
            host.layer?.addSublayer(layer)
            let pulse = CAKeyframeAnimation(keyPath: "opacity")
            pulse.values = animated ? [0, 0.36, 0.12, 0.36, 0] : [0.22, 0.22, 0]
            pulse.duration = 2
            layer.add(pulse, forKey: "launch")
            highlight = layer
        }

        private func content(_ kind: Kind, notice: String?) -> NSView {
            let guide = kind == .guide
            let size = NSSize(width: 254, height: guide ? 188 : 70)
            let view = NSView(frame: NSRect(origin: .zero, size: size))
            func label(_ text: String, _ x: CGFloat, _ top: CGFloat, _ font: NSFont, secondary: Bool = false) {
                let field = NSTextField(labelWithString: text)
                field.font = font
                field.textColor = secondary ? .secondaryLabelColor : .labelColor
                field.sizeToFit()
                field.setFrameOrigin(NSPoint(x: x, y: size.height - top - field.frame.height))
                view.addSubview(field)
            }
            let icon = NSImageView(image: NSApp.applicationIconImage)
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.frame = NSRect(x: 10, y: size.height - 57, width: 46, height: 46)
            view.addSubview(icon)
            label(kind.title, 61, guide ? 24 : 14, .systemFont(ofSize: 15, weight: .semibold))
            guard guide else {
                label(notice ?? "左键折叠或展开 · 右键打开设置", 61, 38, .systemFont(ofSize: 12), secondary: true)
                return view
            }
            for (index, text) in ["折叠或展开", "打开设置"].enumerated() {
                let top = CGFloat(69 + 34 * index)
                let mouse = NSImageView(image: mouseIcon(right: index == 1))
                mouse.frame = NSRect(x: 21, y: size.height - top - 22, width: 18, height: 24)
                mouse.setAccessibilityElement(false)
                view.addSubview(mouse)
                label(index == 0 ? "左键点击" : "右键点击", 52, top, .systemFont(ofSize: 13, weight: .medium))
                label(text, 150, top, .systemFont(ofSize: 13), secondary: true)
            }
            let line = NSBox()
            line.boxType = .separator
            line.frame = NSRect(x: 16, y: 52, width: 222, height: 1)
            view.addSubview(line)
            let done = TipButton(title: "知道了", target: self, action: #selector(dismiss))
            done.isBordered = false
            done.wantsLayer = true
            done.layer?.backgroundColor = NSColor.systemBlue.cgColor
            done.layer?.cornerRadius = 13
            done.attributedTitle = NSAttributedString(string: done.title, attributes: [
                .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 13, weight: .medium)
            ])
            done.frame = NSRect(x: 162, y: 13, width: 76, height: 26)
            view.addSubview(done)
            return view
        }

        private func mouseIcon(right: Bool) -> NSImage {
            NSImage(size: NSSize(width: 18, height: 24), flipped: false) { _ in
                let outline = NSBezierPath(roundedRect: NSRect(x: 1, y: 1, width: 16, height: 22),
                                           xRadius: 8, yRadius: 8)
                NSGraphicsContext.saveGraphicsState()
                outline.addClip()
                NSColor.systemBlue.setFill()
                NSRect(x: right ? 9 : 0, y: 13, width: 9, height: 11).fill()
                NSGraphicsContext.restoreGraphicsState()
                NSColor.labelColor.setStroke()
                outline.lineWidth = 1.25
                outline.stroke()
                return true
            }
        }
    }
}

private final class AnchorPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

private final class TipButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}
