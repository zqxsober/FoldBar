import AppKit
import CryptoKit

struct GitHubRelease: Decodable, Sendable {
    struct Asset: Decodable, Sendable {
        let name: String
        let digest: String?
    }

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case draft, prerelease, assets
    }

    let tagName: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]

    static func version(_ value: String) throws -> [Int] {
        let parts = value.dropFirst(value.hasPrefix("v") ? 1 : 0).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw URLError(.cannotParseResponse) }
        return try parts.map { part in
            guard let number = Int(part), String(number) == part, number >= 0 else {
                throw URLError(.cannotParseResponse)
            }
            return number
        }
    }

    func isUpdate(current: String, skipped: String?) throws -> Bool {
        guard !draft, !prerelease, tagName != skipped else { return false }
        return try Self.version(current).lexicographicallyPrecedes(Self.version(tagName))
    }

    static func latest() async throws -> GitHubRelease {
        let url = URL(string: "https://api.github.com/repos/zqxsober/FoldBar/releases/latest")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("FoldBar", forHTTPHeaderField: "User-Agent")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    func download(to folder: URL) async throws -> URL {
        let version = try Self.version(tagName).map(String.init).joined(separator: ".")
        let name = "FoldBar-\(version)-universal.dmg"
        guard let digest = assets.first(where: { $0.name == name })?.digest,
              let url = URL(string: "https://github.com/zqxsober/FoldBar/releases/download/\(tagName)/\(name)") else {
            throw URLError(.fileDoesNotExist)
        }
        let (file, response) = try await URLSession.shared.download(from: url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https" else {
            throw URLError(.badServerResponse)
        }
        let hash = SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe))
        guard "sha256:" + hash.map({ String(format: "%02x", $0) }).joined() == digest else {
            throw URLError(.cannotDecodeContentData)
        }
        // Never replace an existing user download or the running application.
        var destination = folder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: destination.path) {
            destination = folder.appendingPathComponent("FoldBar-\(version)-\(UUID().uuidString.prefix(8)).dmg")
        }
        try FileManager.default.moveItem(at: file, to: destination)
        return destination
    }
}

@MainActor
final class UpdateChecker {
    private let defaults = UserDefaults.standard
    private let lastCheck = "lastUpdateCheck"
    private let skipped = "skippedUpdateTag"
    private(set) var updateAvailable = false
    private var checking = false
    private var manual = false

    func start() {
        Task { [weak self] in
            var delay = 15
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self else { return }
                let last = self.defaults.object(forKey: self.lastCheck) as? Date ?? .distantPast
                let elapsed = Date().timeIntervalSince(last)
                if !(0..<86400).contains(elapsed) { self.check() }
                delay = 3600
            }
        }
    }

    func check(manually: Bool = false) {
        manual = manual || manually
        guard !checking else { return }
        checking = true
        Task {
            defer { checking = false; manual = false }
            do {
                let release = try await GitHubRelease.latest()
                guard let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                else { throw URLError(.cannotParseResponse) }
                let available = try release.isUpdate(current: current, skipped: manual ? nil : defaults.string(forKey: skipped))
                updateAvailable = available
                defaults.set(Date(), forKey: lastCheck)
                if available {
                    await offer(release, current: current)
                } else if manual {
                    _ = runAlert(alert("已是最新版本", "当前版本为 FoldBar v\(current)。"), activate: true)
                }
            } catch {
                if manual { _ = runAlert(alert("检查更新失败", "暂时无法获取 GitHub 发布信息，请稍后重试。"), activate: true) }
            }
        }
    }

    private func alert(_ title: String, _ message: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        return alert
    }

    private func runAlert(_ alert: NSAlert, activate: Bool) -> NSApplication.ModalResponse {
        if activate {
            return AppActivation.withAllowed { alert.runModal() }
        }
        return alert.runModal()
    }

    private func offer(_ release: GitHubRelease, current: String) async {
        let prompt = alert("发现 FoldBar \(release.tagName)", "当前版本为 v\(current)。可继续使用当前版本，或下载新版安装包。")
        prompt.addButton(withTitle: "下载安装包")
        prompt.addButton(withTitle: "稍后提醒").keyEquivalent = "\u{1b}"
        prompt.addButton(withTitle: "跳过此版本")
        switch runAlert(prompt, activate: manual) {
        case .alertFirstButtonReturn:
            do {
                let folder = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask,
                                                         appropriateFor: nil, create: true)
                let file = try await release.download(to: folder)
                let ready = alert("安装包已校验", "打开镜像后，请退出 FoldBar，将新版拖入「应用程序」。更新后可能需要重新授权原生隐藏。")
                ready.addButton(withTitle: "打开安装包")
                ready.addButton(withTitle: "稍后安装").keyEquivalent = "\u{1b}"
                if runAlert(ready, activate: manual) == .alertFirstButtonReturn, !NSWorkspace.shared.open(file) {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                }
            } catch {
                let failure = alert("下载或校验失败", "当前版本未改动。你可以前往 GitHub 查看正式版安装包。")
                failure.addButton(withTitle: "查看发布页")
                failure.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
                if runAlert(failure, activate: manual) == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(URL(string: "https://github.com/zqxsober/FoldBar/releases/latest")!)
                }
            }
        case .alertThirdButtonReturn:
            updateAvailable = false
            defaults.set(release.tagName, forKey: skipped)
        default:
            break
        }
    }
}
