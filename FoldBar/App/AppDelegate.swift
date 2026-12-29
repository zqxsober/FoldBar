import AppKit

// Explicit gate for the few windows that legitimately require foreground activation
// (alerts and in-process fallback settings), so reopening FoldBar never steals focus.
@MainActor
enum AppActivation {
    private static var activeRequests = 0

    static var isAllowed: Bool {
        activeRequests > 0 || NSApp.modalWindow != nil
    }

    static func begin() {
        activeRequests += 1
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        NSApp.activate()
    }

    static func end() {
        activeRequests = max(0, activeRequests - 1)
    }

    static func withAllowed<T>(_ body: () -> T) -> T {
        begin()
        defer { end() }
        return body()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusBarController: StatusBarController?
    private var settingsPanel: SettingsPanelController?
    private var launchTipPresenter: LaunchTip.Presenter?
    private var updateFlow: UpdateProgressSession.Flow?
    private var instanceLock: FileHandle?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hosted tests use the app executable but must not register menu bar items.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              NSClassFromString("XCTestCase") == nil else { return }
        if SettingsPanelSession.isPanelProcess {
            do {
                settingsPanel = try SettingsPanelSession.showChildPanel()
            } catch {
                NSLog("FoldBar: could not load settings: %@", error.localizedDescription)
                NSApp.terminate(nil)
            }
            return
        }
        if LaunchTip.isTipProcess {
            do {
                launchTipPresenter = try LaunchTip.showChildTip()
            } catch {
                NSLog("FoldBar: could not show launch tip: %@", error.localizedDescription)
                NSApp.terminate(nil)
            }
            return
        }
        if AccessPrompt.isPromptProcess {
            do {
                try AccessPrompt.runChildPrompt()
            } catch {
                NSLog("FoldBar: could not show access prompt: %@", error.localizedDescription)
            }
            NSApp.terminate(nil)
            return
        }
        if UpdateProgressSession.isUpdateProcess {
            do {
                updateFlow = try UpdateProgressSession.showChildPanel()
            } catch {
                NSLog("FoldBar: could not show update window: %@", error.localizedDescription)
                NSApp.terminate(nil)
            }
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("com.foldbar.app.lock")
        guard let lock = Self.acquireInstanceLock(at: url) else {
            NSApp.terminate(nil)
            return
        }
        instanceLock = lock
        let event = NSAppleEventManager.shared().currentAppleEvent
        statusBarController = StatusBarController(login: Self.isLoginLaunch(event))
    }

    static func isLoginLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
            || event.paramDescriptor(forKeyword: keyAELaunchedAsLogInItem) != nil
    }

    static func shouldSuppressActivation(isMainInstance: Bool, allowed: Bool) -> Bool {
        isMainInstance && !allowed
    }

    private func relinquishActivationIfNeeded() {
        guard Self.shouldSuppressActivation(isMainInstance: statusBarController != nil,
                                            allowed: AppActivation.isAllowed) else { return }
        if !NSApp.isHidden { NSApp.hide(nil) }
    }

    func applicationWillBecomeActive(_ notification: Notification) {
        relinquishActivationIfNeeded()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        relinquishActivationIfNeeded()
    }

    func applicationDidResignActive(_ notification: Notification) {
        guard statusBarController != nil, NSApp.isHidden else { return }
        NSApp.unhideWithoutActivation()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        relinquishActivationIfNeeded()
        statusBarController?.showReopenTip()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusBarController?.releaseNativeHiding()
    }

    static func acquireInstanceLock(at url: URL) -> FileHandle? {
        // Atomic across Debug, Release and login launches. The kernel releases it on exit.
        let fd = open(url.path, O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            if errno != EWOULDBLOCK { NSLog("FoldBar: cannot open instance lock (%d)", errno) }
            return nil
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}
