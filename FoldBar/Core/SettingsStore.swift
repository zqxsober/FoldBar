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
        static let lastLaunchVersion = "lastLaunchVersion"
        static let needsGuide = "needsFirstLaunchGuide"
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

    enum Launch: String { case first, upgrade, existing }

    var needsGuide: Bool {
        get { defaults.bool(forKey: Key.needsGuide) }
        set { defaults.set(newValue, forKey: Key.needsGuide) }
    }

    func recordLaunch(version: String) -> Launch {
        let previous = defaults.string(forKey: Key.lastLaunchVersion)
        defaults.set(version, forKey: Key.lastLaunchVersion)
        guard let previous else {
            if defaults.bool(forKey: Key.nativeHidingEnabled) { return .upgrade }
            needsGuide = true
            return .first
        }
        return version.compare(previous, options: .numeric) == .orderedDescending ? .upgrade : .existing
    }

    var savedSystemIconStates: [String: Int] {
        get { defaults.dictionary(forKey: Key.savedSystemIconStates) as? [String: Int] ?? [:] }
        set { defaults.set(newValue, forKey: Key.savedSystemIconStates) }
    }

    // The parent is the only writer for live settings. Timing changes need no status item redraw.
    func apply(autoCollapse: Bool, seconds: Double, arrow: String) -> Bool {
        guard let style = ArrowIconStyle(rawValue: arrow) else { return false }
        if autoCollapseEnabled != autoCollapse { autoCollapseEnabled = autoCollapse }
        if autoCollapseSeconds != seconds { autoCollapseSeconds = seconds }
        let styleChanged = arrowStyle != style
        if styleChanged { arrowStyle = style }
        return styleChanged
    }

    private static func clampedSeconds(_ value: Double) -> Double {
        value.isNaN ? 5 : min(max(value, 2), 30)
    }
}
