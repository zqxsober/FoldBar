import Foundation

enum ManagedSystemIcon: String, CaseIterable {
    case wifi = "WiFi"
    case bluetooth = "Bluetooth"
    case battery = "Battery"
    case sound = "Sound"
    case focusModes = "FocusModes"
    case screenMirroring = "ScreenMirroring"
    case siri = "Siri"

    var title: String {
        switch self {
        case .wifi: "Wi-Fi"
        case .bluetooth: "蓝牙"
        case .battery: "电池"
        case .sound: "声音"
        case .focusModes: "专注模式"
        case .screenMirroring: "屏幕镜像"
        case .siri: "Siri"
        }
    }
}

@MainActor
protocol SystemPreferenceBackend {
    func readValues(for keys: [String]) -> [String: Int]
    func writeValues(_ values: [String: Int]) throws
    func reloadControlCenter()
}

@MainActor
final class SystemIconManager {
    private static let hiddenValue = 8
    private static let defaultVisibleValue = 18

    private let settings: SettingsStore
    private let backend: any SystemPreferenceBackend

    init(settings: SettingsStore, backend: any SystemPreferenceBackend = ControlCenterPreferenceBackend()) {
        self.settings = settings
        self.backend = backend
    }

    func hiddenIcons() -> Set<ManagedSystemIcon> {
        let icons = ManagedSystemIcon.allCases
        let values = backend.readValues(for: icons.map(\.rawValue))
        return Set(icons.filter { values[$0.rawValue] == Self.hiddenValue })
    }

    func setHidden(_ hidden: Bool, for icon: ManagedSystemIcon) throws {
        try setAllHidden(hidden, icons: [icon])
    }

    func setAllHidden(_ hidden: Bool, icons: [ManagedSystemIcon]) throws {
        let keys = Array(Set(icons.map(\.rawValue)))
        guard !keys.isEmpty else { return }

        let currentValues = backend.readValues(for: keys)
        var savedValues = settings.savedSystemIconStates
        var changes: [String: Int] = [:]
        for key in keys {
            let current = currentValues[key]
            if hidden, current != Self.hiddenValue {
                savedValues[key] = current ?? savedValues[key] ?? Self.defaultVisibleValue
                changes[key] = Self.hiddenValue
            } else if !hidden, current == Self.hiddenValue || current == nil {
                let original = savedValues[key] ?? Self.defaultVisibleValue
                changes[key] = original == Self.hiddenValue ? Self.defaultVisibleValue : original
            }
        }
        guard !changes.isEmpty else { return }

        if hidden {
            // Record every restore value before mutating Control Center preferences.
            settings.savedSystemIconStates = savedValues
        }
        try backend.writeValues(changes)
        backend.reloadControlCenter()
    }
}

@MainActor
private struct ControlCenterPreferenceBackend: SystemPreferenceBackend {
    private let domain = "com.apple.controlcenter" as CFString

    func readValues(for keys: [String]) -> [String: Int] {
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        var values: [String: Int] = [:]
        for key in keys {
            values[key] = CFPreferencesCopyValue(
                key as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost
            ) as? Int
        }
        return values
    }

    func writeValues(_ values: [String: Int]) throws {
        for (key, value) in values {
            CFPreferencesSetValue(
                key as CFString, value as NSNumber, domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost
            )
        }
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: "无法保存控制中心设置。"
            ])
        }
    }

    func reloadControlCenter() {
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            process.arguments = ["-HUP", "-u", NSUserName(), "ControlCenter"]
            do {
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus != 0 {
                    NSLog("FoldBar: ControlCenter reload exited with status %d", process.terminationStatus)
                }
            } catch {
                NSLog("FoldBar: ControlCenter reload failed: %@", error.localizedDescription)
            }
        }
    }
}
