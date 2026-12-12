import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusBarController: StatusBarController?
    private var settingsPanel: SettingsPanelController?
    private var instanceLock: FileHandle?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hosted tests use the app executable but must not register menu bar items.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              NSClassFromString("XCTestCase") == nil else { return }
        if SettingsPanelSession.isPanelProcess {
            do {
                settingsPanel = try SettingsPanelSession.makePanel()
                settingsPanel?.show()
            } catch {
                NSLog("FoldBar: could not load settings: %@", error.localizedDescription)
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
        statusBarController = StatusBarController()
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
