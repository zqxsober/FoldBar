import Foundation

// Only system types cross the boundary into the lazily loaded settings bundle.
typealias SettingsPanelContent = (
    settingsChanged: @MainActor (Bool, Double, String, Bool) -> Void,
    resetPositions: @MainActor () -> Void,
    nativeNotice: String?,
    waitingForAccess: Bool,
    setNativeHiding: @MainActor (Bool) -> String?,
    readSystemIcons: @MainActor () -> [(key: String, title: String, isHidden: Bool)],
    setSystemIconsHidden: @MainActor (Bool, String?) throws -> Void,
    openSystemMenuBarSettings: @MainActor () -> Void,
    readLaunchAtLogin: @MainActor () -> Bool,
    setLaunchAtLogin: @MainActor (Bool) throws -> Void,
    checkForUpdates: @MainActor () -> Void,
    quit: @MainActor () -> Void,
    contentSizeChanged: @MainActor (CGSize) -> Void
)
