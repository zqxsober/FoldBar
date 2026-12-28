import AppKit

// The same signed executable hosts the panel on demand. Only the parent owns status items.
@MainActor
final class SettingsPanelSession {
    enum Message: Codable, Equatable {
        case preferences(autoCollapse: Bool, seconds: Double, arrow: String)
        case ready, requestAccess, checkForUpdates, quit

        func encodedLine() throws -> Data {
            var data = try JSONEncoder().encode(self)
            data.append(0x0A)
            return data
        }
    }

    struct Configuration {
        let anchorRect: CGRect
        let updateAvailable: Bool
        let notice: String?
        let waitingForAccess: Bool

        @MainActor
        func makePanel(send: @escaping @MainActor (Message) -> Void,
                       onClose: @escaping @MainActor () -> Void) throws -> SettingsPanelController {
            try SettingsPanelController(
                anchorRect: anchorRect,
                settingsChanged: { send(.preferences(autoCollapse: $0, seconds: $1, arrow: $2)) },
                updateAvailable: updateAvailable,
                nativeNotice: notice,
                waitingForAccess: waitingForAccess,
                requestAccess: { send(.requestAccess) },
                readLaunchAtLogin: { LaunchAtLoginManager().isEnabled },
                setLaunchAtLogin: { try LaunchAtLoginManager().setEnabled($0) },
                checkForUpdates: { send(.checkForUpdates) },
                quit: { send(.quit) },
                onClose: onClose
            )
        }
    }

    private enum State { case starting, ready, local, closed }
    private static let argument = "--foldbar-settings"
    private let process = Process()
    private let lifetime = Pipe()
    private let timeout = AutoCollapseScheduler()
    private let config: Configuration
    private let receive: @MainActor (Message) -> Void
    private let onClose: @MainActor () -> Void
    private var state = State.starting
    private(set) var localPanel: SettingsPanelController?

    init(config: Configuration, receive: @escaping @MainActor (Message) -> Void,
         onClose: @escaping @MainActor () -> Void) {
        self.config = config
        self.receive = receive
        self.onClose = onClose
    }

    func start(timeoutSeconds: Double = 3, launch: (Process) throws -> Void = { try $0.run() }) {
        let events = Pipe()
        process.executableURL = Bundle.main.executableURL?.resolvingSymlinksInPath()
        process.arguments = [Self.argument, NSStringFromRect(config.anchorRect), config.notice ?? "",
                             String(config.waitingForAccess), String(config.updateAvailable)]
        process.standardInput = lifetime
        process.standardOutput = events
        do {
            try launch(process)
        } catch {
            showFallback(reason: error.localizedDescription)
            return
        }
        timeout.schedule(after: timeoutSeconds) { [weak self] in
            self?.showFallback(reason: "startup timed out")
        }

        // Drain messages before treating EOF as a failure or a normal dismissal.
        Task { [weak self] in
            do {
                try await Self.readMessages(from: events.fileHandleForReading) { [weak self] event in
                    guard let self else { return }
                    if event == .ready, self.state == .starting {
                        self.state = .ready
                        self.timeout.cancel()
                    } else if self.state == .ready && event != .ready {
                        self.receive(event)
                    }
                }
            } catch {
                NSLog("FoldBar: settings connection failed: %@", error.localizedDescription)
            }
            guard let self else { return }
            switch self.state {
            case .starting: self.showFallback(reason: "child exited before showing settings")
            case .ready: self.closeAndRelease()
            case .local, .closed: break
            }
        }
    }

    private func showFallback(reason: String) {
        guard state == .starting else { return }
        state = .local
        timeout.cancel()
        lifetime.fileHandleForWriting.closeFile()
        if process.isRunning { process.terminate() }
        NSLog("FoldBar: opening settings in process: %@", reason)
        do {
            let panel = try config.makePanel(send: receive, onClose: { [weak self] in self?.closeAndRelease() })
            localPanel = panel
            panel.show()
        } catch {
            closeAndRelease()
            let alert = NSAlert()
            alert.messageText = "无法打开 FoldBar 设置"
            alert.informativeText = "请确认已完整安装 FoldBar.app。\n" + error.localizedDescription
            NSApp.activate()
            alert.runModal()
        }
    }

    static func readMessages(from input: FileHandle, receive: (Message) -> Void) async throws {
        let decoder = JSONDecoder()
        for try await line in input.bytes.lines {
            receive(try decoder.decode(Message.self, from: Data(line.utf8)))
        }
    }

    func closeAndRelease() {
        guard state != .closed else { return }
        let previous = state
        state = .closed
        timeout.cancel()
        if previous != .local { lifetime.fileHandleForWriting.closeFile() }
        if previous == .starting && process.isRunning { process.terminate() }
        localPanel?.closeAndRelease()
        localPanel = nil
        onClose()
    }

    static var isPanelProcess: Bool {
        CommandLine.arguments.dropFirst().first == argument
    }

    static func showChildPanel() throws -> SettingsPanelController {
        guard CommandLine.arguments.count == 6, let waitingForAccess = Bool(CommandLine.arguments[4]),
              let parent = NSRunningApplication(processIdentifier: getppid())?.executableURL,
              parent.resolvingSymlinksInPath() == Bundle.main.executableURL?.resolvingSymlinksInPath() else {
            throw CocoaError(.executableNotLoadable)
        }
        let anchorRect = NSRectFromString(CommandLine.arguments[2])
        let notice = CommandLine.arguments[3]
        let config = Configuration(anchorRect: anchorRect, updateAvailable: CommandLine.arguments[5] == "true",
                                   notice: notice.isEmpty ? nil : notice, waitingForAccess: waitingForAccess)
        let panel = try config.makePanel(send: send, onClose: { NSApp.terminate(nil) })
        // EOF also occurs if the parent crashes or is force-quit.
        FileHandle.standardInput.readabilityHandler = { [weak panel] input in
            input.readabilityHandler = nil
            DispatchQueue.main.async { [weak panel] in panel?.closeAndRelease() }
        }
        panel.show()
        guard panel.isVisible, panel.frame.height > 1 else { throw CocoaError(.executableNotLoadable) }
        send(.ready)
        return panel
    }

    private static func send(_ message: Message) {
        do {
            try FileHandle.standardOutput.write(contentsOf: message.encodedLine())
        } catch {
            NSLog("FoldBar: failed to send setting: %@", error.localizedDescription)
            NSApp.terminate(nil)
        }
    }
}
