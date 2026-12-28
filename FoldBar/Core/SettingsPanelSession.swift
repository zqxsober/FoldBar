import AppKit

// The same signed executable hosts the panel on demand. Only the parent owns status items.
@MainActor
final class SettingsPanelSession {
    enum Message: Codable, Equatable {
        case preferences(autoCollapse: Bool, seconds: Double, arrow: String, divider: Bool)
        case native(Bool)
        case reset, menuBarSettings, checkForUpdates, quit

        func encodedLine() throws -> Data {
            var data = try JSONEncoder().encode(self)
            data.append(0x0A)
            return data
        }
    }

    private static let argument = "--foldbar-settings"
    private let process = Process()
    private let lifetime = Pipe()
    private var onClose: (() -> Void)?

    init(anchorRect: CGRect, notice: String?, waitingForAccess: Bool,
         receive: @escaping @MainActor (Message) -> Void,
         onClose: @escaping @MainActor () -> Void) throws {
        let events = Pipe()
        process.executableURL = Bundle.main.executableURL?.resolvingSymlinksInPath()
        process.arguments = [Self.argument, NSStringFromRect(anchorRect), notice ?? "", String(waitingForAccess)]
        process.standardInput = lifetime
        process.standardOutput = events
        self.onClose = onClose
        try process.run()

        // Read in order, including the final action sent just before the panel exits.
        Task { [weak self] in
            defer { self?.closeAndRelease() }
            do {
                try await Self.readMessages(from: events.fileHandleForReading) { [weak self] event in
                    guard self?.onClose != nil else { return }
                    receive(event)
                }
            } catch {
                NSLog("FoldBar: settings connection failed: %@", error.localizedDescription)
            }
        }
    }

    static func readMessages(from input: FileHandle, receive: (Message) -> Void) async throws {
        let decoder = JSONDecoder()
        for try await line in input.bytes.lines {
            receive(try decoder.decode(Message.self, from: Data(line.utf8)))
        }
    }

    func closeAndRelease() {
        guard let onClose else { return }
        self.onClose = nil
        lifetime.fileHandleForWriting.closeFile()
        onClose()
    }

    static var isPanelProcess: Bool {
        CommandLine.arguments.dropFirst().first == argument
    }

    static func makePanel() throws -> SettingsPanelController {
        guard CommandLine.arguments.count == 5, let waitingForAccess = Bool(CommandLine.arguments[4]),
              let parent = NSRunningApplication(processIdentifier: getppid())?.executableURL,
              parent.resolvingSymlinksInPath() == Bundle.main.executableURL?.resolvingSymlinksInPath() else {
            throw CocoaError(.executableNotLoadable)
        }
        let anchorRect = NSRectFromString(CommandLine.arguments[2])
        let notice = CommandLine.arguments[3]
        let icons = SystemIconManager(settings: SettingsStore())
        let panel = try SettingsPanelController(
            anchorRect: anchorRect,
            settingsChanged: { send(.preferences(autoCollapse: $0, seconds: $1, arrow: $2, divider: $3)) },
            resetPositions: { send(.reset) },
            nativeNotice: notice.isEmpty ? nil : notice,
            waitingForAccess: waitingForAccess,
            setNativeHiding: { enabled in
                if enabled, let reason = NativeVisibility.availabilityError(onMissingAccess: { send(.native(true)) }) {
                    return reason
                }
                send(.native(enabled))
                return nil
            },
            readSystemIcons: {
                let hidden = icons.hiddenIcons()
                return ManagedSystemIcon.allCases.map { ($0.rawValue, $0.title, hidden.contains($0)) }
            },
            setSystemIconsHidden: { hidden, key in
                if let key {
                    guard let icon = ManagedSystemIcon(rawValue: key) else { return }
                    try icons.setHidden(hidden, for: icon)
                } else {
                    try icons.setAllHidden(hidden, icons: ManagedSystemIcon.allCases)
                }
            },
            openSystemMenuBarSettings: { send(.menuBarSettings) },
            readLaunchAtLogin: { LaunchAtLoginManager().isEnabled },
            setLaunchAtLogin: { try LaunchAtLoginManager().setEnabled($0) },
            checkForUpdates: { send(.checkForUpdates) },
            quit: { send(.quit) },
            onClose: { NSApp.terminate(nil) }
        )
        // EOF also occurs if the parent crashes or is force-quit.
        FileHandle.standardInput.readabilityHandler = { input in
            input.readabilityHandler = nil
            DispatchQueue.main.async { [weak panel] in panel?.closeAndRelease() }
        }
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
