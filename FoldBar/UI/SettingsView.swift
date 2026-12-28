import AppKit
import SwiftUI

@objc(FoldBarSettingsContentController)
@MainActor
final class SettingsContentController: NSViewController {
    override func loadView() {
        guard let content = representedObject as? SettingsPanelContent else {
            preconditionFailure("FoldBar settings panel content is required")
        }
        let hosting = NSHostingView(rootView: SettingsView(content: content))
        hosting.sizingOptions = [.intrinsicContentSize]
        view = hosting
    }
}

private struct SettingsView: View {
    private let content: SettingsPanelContent

    @State private var autoCollapseEnabled: Bool
    @State private var autoCollapseSeconds: Double
    @State private var arrowStyle: ArrowIconStyle
    @State private var showExpandedDivider: Bool
    @State private var nativeHidingEnabled: Bool
    @State private var nativeNotice: String?
    @State private var systemIcons: [SystemIconRow]
    @State private var showSystemIcons = false
    @State private var launchAtLogin: Bool
    @State private var errorMessage: String?

    init(content: SettingsPanelContent) {
        let store = SettingsStore()
        self.content = content
        _autoCollapseEnabled = State(initialValue: store.autoCollapseEnabled)
        _autoCollapseSeconds = State(initialValue: store.autoCollapseSeconds)
        _arrowStyle = State(initialValue: store.arrowStyle)
        _showExpandedDivider = State(initialValue: store.showExpandedDivider)
        _nativeHidingEnabled = State(initialValue: store.nativeHidingEnabled)
        _nativeNotice = State(initialValue: content.nativeNotice)
        if #available(macOS 26.0, *) {
            _systemIcons = State(initialValue: [])
        } else {
            _systemIcons = State(initialValue: content.readSystemIcons().map(SystemIconRow.init))
        }
        _launchAtLogin = State(initialValue: content.readLaunchAtLogin())
    }

    var body: some View {
        sections
            .frame(width: 276)
            .fixedSize(horizontal: false, vertical: true)
            .controlSize(.small)
            .onGeometryChange(for: CGSize.self, of: { $0.size }, action: content.contentSizeChanged)
            .onChange(of: autoCollapseEnabled) { sendSettings() }
            .onChange(of: autoCollapseSeconds) { sendSettings() }
            .onChange(of: arrowStyle) { sendSettings() }
            .onChange(of: showExpandedDivider) { sendSettings() }
    }

    private func sendSettings() {
        content.settingsChanged(autoCollapseEnabled, autoCollapseSeconds, arrowStyle.rawValue, showExpandedDivider)
    }

    private var waitingForAccess: Bool {
        nativeHidingEnabled && content.waitingForAccess
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 9) {
            header
            Divider()
            Toggle("自动折叠", isOn: $autoCollapseEnabled)
                .toggleStyle(.switch)
            if autoCollapseEnabled {
                HStack(spacing: 8) {
                    Slider(value: $autoCollapseSeconds, in: 2...30, step: 1)
                        .accessibilityLabel("自动折叠倒计时")
                        .accessibilityValue("\(Int(autoCollapseSeconds)) 秒")
                    Text("\(Int(autoCollapseSeconds)) 秒")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)
                }
            }

            Divider()
            HStack {
                Text("箭头样式")
                Spacer()
                Picker("箭头样式", selection: $arrowStyle) {
                    Text(verbatim: "<").tag(ArrowIconStyle.single)
                    Text(verbatim: "<<").tag(ArrowIconStyle.double)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 75)
            }
            if ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27 {
                Toggle("原生隐藏（实验性）", isOn: Binding(
                    get: { nativeHidingEnabled },
                    set: { enabled in
                        nativeNotice = content.setNativeHiding(enabled)
                        if nativeNotice == nil { nativeHidingEnabled = enabled }
                    }
                ))
                .toggleStyle(.switch)
                Text("按应用隐藏箭头左侧的图标。需要辅助功能授权，使用私有接口，可能影响时钟、录音和摄像头提示。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if waitingForAccess {
                    HStack {
                        Text("等待授权 · 当前使用基础模式").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("前往授权") { _ = content.setNativeHiding(true) }
                    }
                } else if let nativeNotice {
                    Text(nativeNotice).font(.caption).foregroundStyle(.orange)
                }
            }
            if !nativeHidingEnabled || waitingForAccess {
                Toggle("展开时显示分界线", isOn: $showExpandedDivider)
                    .toggleStyle(.switch)
            }
            Button("重置菜单栏位置", action: content.resetPositions)

            Divider()
            if #available(macOS 26.0, *) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(nativeHidingEnabled && !waitingForAccess ? "原生隐藏仅按应用分组，系统图标请在系统设置中管理。" : "系统图标（Wi-Fi、蓝牙、电池等）可按住 ⌘ 拖到 FoldBar 左侧一并折叠，或在系统设置中管理。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("打开「菜单栏」系统设置…", action: content.openSystemMenuBarSettings)
                    Text("控制中心和时钟由 macOS 固定。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                systemIconSettings
            }

            Divider()
            Toggle("登录时启动", isOn: Binding(
                get: { launchAtLogin },
                set: { enabled in
                    perform { try content.setLaunchAtLogin(enabled) }
                    launchAtLogin = content.readLaunchAtLogin()
                }
            ))
            .toggleStyle(.switch)
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()
            Button("退出 FoldBar", action: content.quit)
                .keyboardShortcut("q", modifiers: .command)
        }
        .padding(14)
    }

    private var header: some View {
        HStack(spacing: 7) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 23, height: 23)
                .accessibilityHidden(true)
            Text(verbatim: "FoldBar")
                .font(.headline)
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                Text(verbatim: "v\(version)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.primary.opacity(0.08), in: Capsule())
            }
            Spacer(minLength: 0)
            Button("检查更新", action: content.checkForUpdates)
                .buttonStyle(.link)
        }
    }

    private var systemIconSettings: some View {
        VStack(alignment: .leading, spacing: 7) {
            Toggle("隐藏常用系统图标", isOn: Binding(
                get: { !systemIcons.isEmpty && systemIcons.allSatisfy(\.isHidden) },
                set: { updateSystemIcons(hidden: $0, key: nil) }
            ))
            .toggleStyle(.switch)
            DisclosureGroup("逐项管理", isExpanded: $showSystemIcons) {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(systemIcons) { icon in
                        Toggle(isOn: Binding(
                            get: { systemIcons.first { $0.id == icon.id }?.isHidden ?? false },
                            set: { updateSystemIcons(hidden: $0, key: icon.id) }
                        )) {
                            Text(icon.title)
                        }
                        .toggleStyle(.switch)
                        .accessibilityLabel("隐藏\(icon.title)")
                    }
                }
                .padding(.top, 6)
            }
            Text("控制中心和时钟由 macOS 固定。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func updateSystemIcons(hidden: Bool, key: String?) {
        perform { try content.setSystemIconsHidden(hidden, key) }
        systemIcons = content.readSystemIcons().map(SystemIconRow.init)
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private struct SystemIconRow: Identifiable {
        let id: String
        let title: String
        let isHidden: Bool

        init(_ icon: (key: String, title: String, isHidden: Bool)) {
            id = icon.key
            title = icon.title
            isHidden = icon.isHidden
        }
    }
}
