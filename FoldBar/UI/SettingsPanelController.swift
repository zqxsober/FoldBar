import AppKit

@MainActor
final class SettingsPanelController: NSPanel, NSWindowDelegate {
    private let anchorRect: CGRect
    private var hostingController: NSViewController?
    private var scrollView: NSScrollView?
    private var onClose: (() -> Void)?

    init(
        anchorRect: CGRect,
        settingsChanged: @escaping @MainActor (Bool, Double, String, Bool) -> Void,
        resetPositions: @escaping @MainActor () -> Void,
        nativeNotice: String? = nil,
        waitingForAccess: Bool = false,
        setNativeHiding: @escaping @MainActor (Bool) -> String? = { _ in nil },
        readSystemIcons: @escaping @MainActor () -> [(key: String, title: String, isHidden: Bool)],
        setSystemIconsHidden: @escaping @MainActor (Bool, String?) throws -> Void,
        openSystemMenuBarSettings: @escaping @MainActor () -> Void,
        readLaunchAtLogin: @escaping @MainActor () -> Bool,
        setLaunchAtLogin: @escaping @MainActor (Bool) throws -> Void,
        checkForUpdates: @escaping @MainActor () -> Void = {},
        quit: @escaping @MainActor () -> Void,
        onClose: @escaping @MainActor () -> Void
    ) throws {
        self.anchorRect = anchorRect
        self.onClose = onClose
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 276, height: 1),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )

        level = .statusBar
        isFloatingPanel = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        title = "FoldBar"
        delegate = self

        guard let bundleURL = Bundle.main.builtInPlugInsURL?.appendingPathComponent("FoldBarSettings.bundle"),
              let bundle = Bundle(url: bundleURL) else {
            throw CocoaError(.fileNoSuchFile)
        }
        try bundle.loadAndReturnError()
        guard let type = bundle.principalClass as? NSViewController.Type else {
            throw CocoaError(.executableNotLoadable)
        }
        let controller = type.init(nibName: nil, bundle: nil)
        let content: SettingsPanelContent = (
            settingsChanged, resetPositions, nativeNotice, waitingForAccess, setNativeHiding,
            readSystemIcons, setSystemIconsHidden, openSystemMenuBarSettings,
            readLaunchAtLogin, setLaunchAtLogin, checkForUpdates, quit, { [weak self] size in
                // A window frame change must happen outside the SwiftUI layout pass.
                DispatchQueue.main.async { [weak self] in self?.fitPanel(to: size) }
            }
        )
        controller.representedObject = content
        hostingController = controller

        let cornerRadius: CGFloat = 16
        let material: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            material = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            material = effect
        }
        // Clip the entire panel, including the hosted content behind the glass.
        material.wantsLayer = true
        material.layer?.cornerRadius = cornerRadius
        material.layer?.cornerCurve = .continuous
        material.layer?.masksToBounds = true
        contentView = material
        installMaterialContent(controller.view)
    }

    override var canBecomeKey: Bool { true }

    func show() {
        if let hostingView = hostingController?.view {
            fitPanel(to: hostingView.fittingSize)
        }
        NSApp.activate()
        makeKeyAndOrderFront(nil)
    }

    override func cancelOperation(_ sender: Any?) {
        closeAndRelease()
    }

    func windowDidResignKey(_ notification: Notification) {
        closeAndRelease()
    }

    func closeAndRelease() {
        guard let onClose else { return }
        self.onClose = nil
        delegate = nil
        orderOut(nil)
        contentView = nil
        scrollView = nil
        hostingController = nil
        onClose()
    }

    private func fitPanel(to fittingSize: CGSize) {
        guard let hostingView = hostingController?.view,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: anchorRect.midX, y: anchorRect.midY)) })
                ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let preferred = CGSize(width: ceil(fittingSize.width), height: ceil(fittingSize.height))
        let size = CGSize(
            width: min(preferred.width, visible.width - 16),
            height: min(preferred.height, min(anchorRect.minY - 6, visible.maxY - 8) - visible.minY - 8)
        )
        guard size.width > 0, size.height > 0 else { return }
        let origin = PanelPositioner.calculateOrigin(anchorRect: anchorRect, panelSize: size, visibleFrame: visible)
        let newFrame = CGRect(origin: origin, size: size)
        if newFrame != frame {
            setFrame(newFrame, display: true)
            invalidateShadow()
        }

        if size.height < preferred.height {
            let scroll = scrollView ?? NSScrollView()
            if scrollView == nil {
                scroll.drawsBackground = false
                scroll.hasVerticalScroller = true
                scroll.scrollerStyle = .overlay
                installMaterialContent(scroll)
                hostingView.autoresizingMask = []
                hostingView.frame = CGRect(origin: .zero, size: preferred)
                scroll.documentView = hostingView
                let top = hostingView.isFlipped ? 0 : preferred.height - scroll.contentSize.height
                scroll.contentView.scroll(to: CGPoint(x: 0, y: max(0, top)))
                scroll.reflectScrolledClipView(scroll.contentView)
                scrollView = scroll
            } else {
                hostingView.setFrameSize(preferred)
            }
        } else if let scrollView {
            scrollView.documentView = nil
            self.scrollView = nil
            installMaterialContent(hostingView)
        }
    }

    private func installMaterialContent(_ view: NSView) {
        guard let material = contentView else { return }
        view.frame = material.bounds
        view.autoresizingMask = [.width, .height]
        if #available(macOS 26.0, *), let glass = material as? NSGlassEffectView {
            glass.contentView = view
        } else {
            material.subviews = [view]
        }
    }
}
