import Foundation

// Only system types cross the boundary into the lazily loaded settings bundle.
typealias SettingsPanelContent = (
    settingsChanged: @MainActor (Bool, Double, String) -> Void,
    updateAvailable: Bool,
    nativeNotice: String?,
    waitingForAccess: Bool,
    requestAccess: @MainActor () -> Void,
    readLaunchAtLogin: @MainActor () -> Bool,
    setLaunchAtLogin: @MainActor (Bool) throws -> Void,
    checkForUpdates: @MainActor () -> Void,
    quit: @MainActor () -> Void,
    contentSizeChanged: @MainActor (CGSize) -> Void
)
