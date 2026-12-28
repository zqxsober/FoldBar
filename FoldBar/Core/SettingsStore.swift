import Foundation

enum ArrowIconStyle: String {
    case single
    case double
}

@MainActor
final class SettingsStore {
    private enum Key {
        static let autoCollapseEnabled = "autoCollapseEnabled"
        static let autoCollapseSeconds = "autoCollapseSeconds"
        static let arrowStyle = "arrowStyle"
        static let showExpandedDivider = "showExpandedDivider"
        static let lastLaunchVersion = "lastLaunchVersion"
        static let nativeHidingEnabled = "nativeHidingEnabled"
        static let savedSystemIconStates = "savedSystemIconStates"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var autoCollapseEnabled: Bool {
        get { defaults.object(forKey: Key.autoCollapseEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.autoCollapseEnabled) }
    }

    var autoCollapseSeconds: Double {
        get { Self.clampedSeconds(defaults.object(forKey: Key.autoCollapseSeconds) as? Double ?? 5) }
        set { defaults.set(Self.clampedSeconds(newValue), forKey: Key.autoCollapseSeconds) }
    }

    var arrowStyle: ArrowIconStyle {
        get {
            let value = defaults.string(forKey: Key.arrowStyle) ?? ""
            return ArrowIconStyle(rawValue: value) ?? .single
        }
        set { defaults.set(newValue.rawValue, forKey: Key.arrowStyle) }
    }

    var showExpandedDivider: Bool {
        get { defaults.object(forKey: Key.showExpandedDivider) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.showExpandedDivider) }
    }

    var nativeHidingEnabled: Bool {
        get {
            defaults.object(forKey: Key.nativeHidingEnabled) as? Bool
                ?? (ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27)
        }
        set { defaults.set(newValue, forKey: Key.nativeHidingEnabled) }
    }

    // Older builds did not record their version. Only an explicit opt-in identifies a legacy upgrade.
    func recordLaunch(version: String) -> Bool {
        let previous = defaults.string(forKey: Key.lastLaunchVersion)
        defaults.set(version, forKey: Key.lastLaunchVersion)
        guard nativeHidingEnabled else { return false }
        guard let previous else { return defaults.bool(forKey: Key.nativeHidingEnabled) }
        return version.compare(previous, options: .numeric) == .orderedDescending
    }

    var savedSystemIconStates: [String: Int] {
        get { defaults.dictionary(forKey: Key.savedSystemIconStates) as? [String: Int] ?? [:] }
        set { defaults.set(newValue, forKey: Key.savedSystemIconStates) }
    }

    // The parent is the only writer for live settings. Slider changes need no status item redraw.
    func apply(autoCollapse: Bool, seconds: Double, arrow: String, divider: Bool) -> Bool {
        guard let style = ArrowIconStyle(rawValue: arrow) else { return false }
        if autoCollapseEnabled != autoCollapse { autoCollapseEnabled = autoCollapse }
        if autoCollapseSeconds != seconds { autoCollapseSeconds = seconds }
        let styleChanged = arrowStyle != style
        let dividerChanged = showExpandedDivider != divider
        if styleChanged { arrowStyle = style }
        if dividerChanged { showExpandedDivider = divider }
        return styleChanged || dividerChanged
    }

    private static func clampedSeconds(_ value: Double) -> Double {
        value.isNaN ? 5 : min(max(value, 2), 30)
    }
}
