import AppKit

@MainActor
final class LaunchTip: NSObject, NSPopoverDelegate {
    enum Kind {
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

    private let timer = AutoCollapseScheduler()
    private var popover: NSPopover?
    private var highlight: CALayer?

    @discardableResult
    func show(_ kind: Kind, on button: NSStatusBarButton, notice: String? = nil) -> Bool {
        guard let window = button.window, window.isVisible, window.frame.height > 0,
              NSApp.modalWindow == nil else { return false }
        dismiss()
        let view = NSViewController()
        view.view = content(kind, notice: notice)
        let tip = NSPopover()
        tip.contentViewController = view
        tip.behavior = .transient
        tip.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        tip.delegate = self
        popover = tip
        tip.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        guard tip.isShown else { dismiss(); return false }
        pulse(button, animated: tip.animates)
        timer.schedule(after: kind.duration) { [weak self] in self?.dismiss() }
        return true
    }

    @objc func dismiss() {
        timer.cancel()
        highlight?.removeFromSuperlayer()
        highlight = nil
        popover?.delegate = nil
        popover?.close()
        popover = nil
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === popover else { return }
        popover = nil
        dismiss()
    }

    private func pulse(_ button: NSStatusBarButton, animated: Bool) {
        button.wantsLayer = true
        let layer = CALayer()
        layer.frame = button.bounds.insetBy(dx: 1, dy: 2)
        layer.cornerRadius = 6
        layer.backgroundColor = NSColor.systemBlue.cgColor
        layer.opacity = 0
        button.layer?.addSublayer(layer)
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
        let done = NSButton(title: "知道了", target: self, action: #selector(dismiss))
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
