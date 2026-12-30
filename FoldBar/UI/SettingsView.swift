import AppKit
import SwiftUI

struct SettingsView: View {
    private let content: SettingsPanelContent

    @State private var autoCollapseEnabled: Bool
    @State private var autoCollapseSeconds: Double
    @State private var arrowStyle: ArrowIconStyle
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var launchAtLogin: Bool
    @State private var showsVersion = false
    @State private var errorMessage: String?

    init(content: SettingsPanelContent) {
        let store = SettingsStore()
        self.content = content
        _autoCollapseEnabled = State(initialValue: store.autoCollapseEnabled)
        _autoCollapseSeconds = State(initialValue: store.autoCollapseSeconds)
        _arrowStyle = State(initialValue: store.arrowStyle)
        _launchAtLogin = State(initialValue: content.readLaunchAtLogin())
    }

    var body: some View {
        sections
            .frame(width: 276)
            .fixedSize(horizontal: false, vertical: true)
            .controlSize(.small)
            .onGeometryChange(for: CGSize.self, of: { $0.size }, action: content.contentSizeChanged)
            .onChange(of: arrowStyle) { sendSettings() }
    }

    private func sendSettings() {
        content.settingsChanged(autoCollapseEnabled, autoCollapseSeconds, arrowStyle.rawValue)
    }

    private var cardBackground: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let dark = scheme == .dark
        return shape
            .fill(.white.opacity(dark ? 0.13 : 0.88))
            .overlay {
                shape.strokeBorder(.primary.opacity(dark ? 0.16 : 0.10), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(dark ? 0.14 : 0.06), radius: 2, y: 1)
    }

    private func card<Control: View>(_ title: LocalizedStringKey, @ViewBuilder control: () -> Control) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.system(size: 13, weight: .medium))
            control().frame(width: 52, height: 24)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background { cardBackground }
    }

    private var autoCollapseSettings: some View {
        let presets = [2, 3, 5, 10, 15, 30]
        let seconds = Int(autoCollapseSeconds)
        let selection = Binding<Int>(
            get: { autoCollapseEnabled ? seconds : 0 },
            set: { value in
                autoCollapseEnabled = value != 0
                if autoCollapseEnabled { autoCollapseSeconds = Double(value) }
                sendSettings()
            }
        )
        return card("自动折叠") {
            Menu {
                Picker("自动折叠", selection: selection) {
                    Text("永不").tag(0)
                    Divider()
                    ForEach(presets, id: \.self) { value in
                        Text("\(value) 秒").tag(value)
                    }
                    if autoCollapseEnabled && !presets.contains(seconds) {
                        Text("\(seconds) 秒").tag(seconds)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Divider()
                Menu("自定义") {
                    ForEach(2...30, id: \.self) { value in
                        Button("\(value) 秒") { selection.wrappedValue = value }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(autoCollapseEnabled ? "\(seconds) 秒" : "永不")
                        .font(.system(size: 11).monospacedDigit())
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .background((scheme == .dark ? Color.white : Color.black).opacity(0.075),
                        in: RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel("自动折叠")
            .accessibilityValue(autoCollapseEnabled ? "\(seconds) 秒" : "永不")
        }
    }

    private var sections: some View {
        VStack(spacing: 7) {
            header.padding(.bottom, 4)
            HStack(spacing: 7) {
                autoCollapseSettings
                card("箭头样式") {
                    Picker("箭头样式", selection: $arrowStyle) {
                        Image(systemName: "chevron.left").accessibilityLabel("单箭头").tag(ArrowIconStyle.single)
                        Image(systemName: "chevron.left.2").accessibilityLabel("双箭头").tag(ArrowIconStyle.double)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.regular)
                }
            }
            Toggle(isOn: Binding(
                get: { launchAtLogin },
                set: { enabled in
                    perform { try content.setLaunchAtLogin(enabled) }
                    launchAtLogin = content.readLaunchAtLogin()
                }
            )) {
                Text("登录时启动")
                    .font(.system(size: 13, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .padding(.horizontal, 12)
            .frame(height: 46)
            .background { cardBackground }

            if content.waitingForAccess {
                HStack {
                    Text("折叠需要授权").foregroundStyle(.secondary)
                    Spacer()
                    Button("前往授权", action: content.requestAccess)
                }
            } else if let notice = content.nativeNotice {
                Text(notice).font(.caption).foregroundStyle(.secondary)
            }
            if let errorMessage {
                Text(errorMessage).font(.caption).foregroundStyle(.secondary)
            }
            footer.padding(.top, 4)
        }
        .padding(12)
        .background(Color.black.opacity(scheme == .light ? 0.065 : 0))
    }

    private var footer: some View {
        HStack(spacing: 7) {
            Button(action: content.checkForUpdates) {
                HStack(spacing: 7) {
                    Image(systemName: "arrow.clockwise")
                    Text(content.updateAvailable ? "查看新版本" : "检查更新")
                }
                .foregroundStyle(content.updateAvailable ? Color.accentColor : Color.primary)
                .padding(.leading, 12)
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .contentShape(Rectangle())
            }
            Button(action: content.quit) {
                HStack(spacing: 7) {
                    Image(systemName: "power").accessibilityHidden(true)
                    Text("退出应用")
                }
                .padding(.trailing, 12)
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .trailing)
                .contentShape(Rectangle())
            }
            .keyboardShortcut("q", modifiers: .command)
        }
        .overlay {
            HStack { Divider() }.frame(height: 20)
        }
        .font(.system(size: 13))
        .buttonStyle(.plain)
    }

    private var header: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 23, height: 23)
                    .rotationEffect(.degrees(showsVersion && !reduceMotion ? -9 : 0), anchor: .bottom)
                    .offset(y: showsVersion && !reduceMotion ? -2 : 0)
                    .accessibilityHidden(true)
                Text(verbatim: "FoldBar")
                    .font(.system(size: 14, weight: .semibold))
            }
            .contentShape(Rectangle())
            .onHover { hovering in
                let animation: Animation = hovering ? .spring(duration: 0.34, bounce: 0.32) : .easeOut(duration: 0.16)
                withAnimation(reduceMotion ? nil : animation) {
                    showsVersion = hovering
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue(Text(verbatim: version ?? ""))
            if showsVersion, let version {
                HStack(spacing: 5) {
                    Image(systemName: "pawprint.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(red: 1, green: 0.8, blue: 0.16))
                        .rotationEffect(.degrees(-15))
                    Text(verbatim: "v\(version)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background {
                    RoundedRectangle(cornerRadius: 6)
                        .overlay(alignment: .leading) {
                            Rectangle().frame(width: 6, height: 6)
                                .rotationEffect(.degrees(45)).offset(x: -2)
                        }
                        .foregroundStyle(Color.black)
                        .compositingGroup()
                        .opacity(0.82)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.65, anchor: .leading)))
                .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
        }
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
