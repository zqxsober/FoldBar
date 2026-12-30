import AppKit
import CryptoKit
import SwiftUI

struct DownloadProgress: Sendable, Equatable {
    let received: Int64
    let expected: Int64?
    let verifying: Bool

    var fraction: Double? {
        guard let expected, expected > 0 else { return nil }
        return min(1, max(0, Double(received) / Double(expected)))
    }

    var percentText: String {
        if verifying { return "100%" }
        guard received > 0, let fraction else { return "" }
        return "\(Int((fraction * 100).rounded()))%"
    }

    var summary: String {
        if verifying { return "正在校验安装包完整性…" }
        guard received > 0 else { return "正在连接 GitHub…" }
        let format = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        if let expected, expected > 0 {
            return "已下载 \(format(received)) / \(format(expected))"
        }
        return "已下载 \(format(received))"
    }
}

struct GitHubRelease: Decodable, Sendable, Equatable {
    struct Asset: Decodable, Sendable, Equatable {
        let name: String
        let digest: String?
        let size: Int64?

        init(name: String, digest: String?, size: Int64? = nil) {
            self.name = name
            self.digest = digest
            self.size = size
        }
    }

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case draft, prerelease, assets, body
    }

    let tagName: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]
    var body: String?

    var releasePage: URL {
        URL(string: "https://github.com/zqxsober/FoldBar/releases/tag/")!.appendingPathComponent(tagName)
    }

    var releaseNotes: [String] {
        let lines = (body ?? "").split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        // Older releases used a feature heading instead of a dedicated summary.
        let summary = lines.firstIndex(of: "## 本次更新")
        var notes: [String] = []
        for line in lines.dropFirst(summary.map { $0 + 1 } ?? 0) {
            if line.hasPrefix("#") {
                if summary != nil || !notes.isEmpty || ["## 更新详情", "## 安装与升级", "## SHA-256"].contains(line) { break }
                continue
            }
            guard line.hasPrefix("- ") || line.hasPrefix("* ") else { continue }
            let title = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty else { continue }
            notes.append(title)
            if notes.count == 4 { break }
        }
        return notes
    }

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

    func universalAsset() throws -> (name: String, digest: String, size: Int64?) {
        let version = try Self.version(tagName).map(String.init).joined(separator: ".")
        let name = "FoldBar-\(version)-universal.dmg"
        guard let asset = assets.first(where: { $0.name == name }),
              let digest = asset.digest, digest.hasPrefix("sha256:") else {
            throw URLError(.fileDoesNotExist)
        }
        return (name, digest, asset.size)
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

    func download(
        to folder: URL,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }
    ) async throws -> URL {
        let asset = try universalAsset()
        let version = try Self.version(tagName).map(String.init).joined(separator: ".")
        guard let url = URL(string: "https://github.com/zqxsober/FoldBar/releases/download/\(tagName)/\(asset.name)") else {
            throw URLError(.fileDoesNotExist)
        }
        onProgress(DownloadProgress(received: 0, expected: asset.size, verifying: false))
        let (file, response) = try await DownloadTransfer.download(
            from: url,
            fallbackExpectedBytes: asset.size,
            onProgress: onProgress
        )
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https" else {
            throw URLError(.badServerResponse)
        }
        let verifiedSize = asset.size ?? 1
        onProgress(DownloadProgress(received: verifiedSize, expected: verifiedSize, verifying: true))
        let hash = SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe))
        guard "sha256:" + hash.map({ String(format: "%02x", $0) }).joined() == asset.digest else {
            throw URLError(.cannotDecodeContentData)
        }
        // Never replace an existing user download or the running application.
        var destination = folder.appendingPathComponent(asset.name)
        if FileManager.default.fileExists(atPath: destination.path) {
            destination = folder.appendingPathComponent("FoldBar-\(version)-\(UUID().uuidString.prefix(8)).dmg")
        }
        try FileManager.default.moveItem(at: file, to: destination)
        return destination
    }
}

private final class DownloadTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let fallbackExpectedBytes: Int64?
    private let onProgress: @Sendable (DownloadProgress) -> Void
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var downloadedFile: URL?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var cancelled = false

    private init(fallbackExpectedBytes: Int64?, onProgress: @escaping @Sendable (DownloadProgress) -> Void) {
        self.fallbackExpectedBytes = fallbackExpectedBytes
        self.onProgress = onProgress
    }

    static func download(
        from url: URL,
        fallbackExpectedBytes: Int64?,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> (URL, URLResponse) {
        let transfer = DownloadTransfer(fallbackExpectedBytes: fallbackExpectedBytes, onProgress: onProgress)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                transfer.start(url: url, continuation: continuation)
            }
        } onCancel: {
            transfer.cancel()
        }
    }

    private func start(url: URL, continuation: CheckedContinuation<(URL, URLResponse), Error>) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let createdSession = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("FoldBar", forHTTPHeaderField: "User-Agent")
        let createdTask = createdSession.downloadTask(with: request)

        lock.lock()
        if cancelled {
            lock.unlock()
            createdSession.invalidateAndCancel()
            continuation.resume(throwing: URLError(.cancelled))
            return
        }
        self.continuation = continuation
        self.session = createdSession
        self.task = createdTask
        lock.unlock()

        createdTask.resume()
    }

    private func cancel() {
        lock.lock()
        cancelled = true
        let activeTask = task
        let activeSession = session
        lock.unlock()
        activeTask?.cancel()
        activeSession?.invalidateAndCancel()
    }

    private func finish(_ result: Result<(URL, URLResponse), Error>) {
        lock.lock()
        let activeContinuation = continuation
        continuation = nil
        let activeSession = session
        session = nil
        task = nil
        let leftover = downloadedFile
        if case .success = result { downloadedFile = nil }
        lock.unlock()

        if case .failure = result, let leftover {
            try? FileManager.default.removeItem(at: leftover)
        }
        activeSession?.finishTasksAndInvalidate()
        activeContinuation?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : fallbackExpectedBytes
        onProgress(DownloadProgress(received: totalBytesWritten, expected: expected, verifying: false))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // Foundation deletes `location` as soon as this callback returns.
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("FoldBar-download-\(UUID().uuidString).tmp")
        do {
            try FileManager.default.moveItem(at: location, to: temp)
            lock.lock()
            downloadedFile = temp
            lock.unlock()
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(error))
            return
        }
        lock.lock()
        let file = downloadedFile
        lock.unlock()
        guard let file, let response = task.response else {
            finish(.failure(URLError(.cannotOpenFile)))
            return
        }
        finish(.success((file, response)))
    }
}

// Vector running/prowling FoldBar black cat track (zero bundled image assets).
@MainActor
final class CatProgressView: NSView {
    enum Mode: Equatable {
        case checking
        case available
        case connecting
        case downloading(Double)
        case verifying
        case ready
        case upToDate
        case failed
    }

    private(set) var mode: Mode = .checking
    private var displayedProgress: CGFloat = 0.5
    private var targetProgress: CGFloat = 0.5
    private var phase: CGFloat = 0
    private var timer: Timer?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        startAnimating()
    }

    required init?(coder: NSCoder) { nil }

    func setMode(_ newMode: Mode) {
        mode = newMode
        switch newMode {
        case .checking, .available:
            displayedProgress = 0.5
            targetProgress = 0.5
            startAnimating()
        case .connecting:
            displayedProgress = 0.08
            targetProgress = 0.08
            startAnimating()
        case let .downloading(fraction):
            targetProgress = CGFloat(min(1, max(0, fraction)))
            startAnimating()
        case .verifying:
            targetProgress = 1
            displayedProgress = 1
            startAnimating()
        case .ready:
            targetProgress = 1
            displayedProgress = 1
            stopAnimating()
        case .upToDate:
            targetProgress = 0.5
            displayedProgress = 0.5
            stopAnimating()
        case .failed:
            stopAnimating()
        }
        needsDisplay = true
    }

    func stopAnimating() {
        timer?.invalidate()
        timer = nil
    }

    private func startAnimating() {
        guard timer == nil else { return }
        let tick = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        RunLoop.main.add(tick, forMode: .common)
        timer = tick
    }

    private func step() {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !reduceMotion {
            let speed: CGFloat = (mode == .verifying || mode == .available) ? 0.14 : 0.42
            phase += speed
            if phase > .pi * 200 { phase -= .pi * 200 }
        }
        switch mode {
        case .checking:
            displayedProgress = reduceMotion ? 0.5 : (0.5 + 0.36 * sin(phase * 0.24))
        case .available:
            displayedProgress = 0.5
        case .connecting:
            displayedProgress = reduceMotion ? 0.10 : (0.10 + 0.045 * sin(phase * 0.45))
        case .downloading:
            displayedProgress += (targetProgress - displayedProgress) * 0.25
            if abs(targetProgress - displayedProgress) < 0.002 { displayedProgress = targetProgress }
        case .verifying, .ready:
            displayedProgress = 1
        case .upToDate, .failed:
            break
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let trackHeight: CGFloat = 7
        let trackRect = NSRect(x: 0, y: bounds.height - trackHeight - 2, width: bounds.width, height: trackHeight)
        let radius = trackHeight / 2

        let clamped = min(1, max(0, displayedProgress))
        let catScale: CGFloat = 1.02
        let minRunX = trackRect.minX + 14 * catScale
        let maxRunX = trackRect.maxX - 11 * catScale
        let catX = minRunX + (maxRunX - minRunX) * clamped

        switch mode {
        case .checking, .available, .upToDate, .failed:
            break
        case .connecting, .downloading, .verifying, .ready:
            let trackColor = isDark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.10)
            trackColor.setFill()
            NSBezierPath(roundedRect: trackRect, xRadius: radius, yRadius: radius).fill()

            let fillWidth = clamped == 1 ? trackRect.width : max(trackHeight, catX - trackRect.minX + 4)
            let fillRect = NSRect(x: trackRect.minX, y: trackRect.minY, width: fillWidth, height: trackHeight)
            cg.saveGState()
            NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius).addClip()
            let colors: [NSColor]
            switch mode {
            case .ready:
                colors = [NSColor(srgbRed: 0.04, green: 0.48, blue: 1, alpha: 1),
                          NSColor(srgbRed: 0.20, green: 0.76, blue: 0.98, alpha: 1)]
            default:
                colors = [NSColor(srgbRed: 0.04, green: 0.48, blue: 1, alpha: 1),
                          NSColor(srgbRed: 0.22, green: 0.72, blue: 1, alpha: 1)]
            }
            NSGradient(colors: colors)?.draw(in: fillRect, angle: 0)
            cg.restoreGState()
        }

        let sitting = mode == .available || mode == .verifying || mode == .ready || mode == .upToDate || mode == .failed
        let facingLeft = mode == .checking && !reduceMotion && cos(phase * 0.24) < 0

        if mode == .downloading(0) || { if case .downloading = mode { return true }; return false }() || mode == .connecting {
            if !sitting && clamped > 0.08 && !reduceMotion {
                for (index, dx) in [(0, CGFloat(18)), (1, CGFloat(26)), (2, CGFloat(33))] {
                    let px = catX - dx * catScale
                    guard px > trackRect.minX + 4 else { continue }
                    let alpha = CGFloat(0.55 - Double(index) * 0.16)
                    let dotR = CGFloat(2.2 - Double(index) * 0.45) * catScale
                    let py = trackRect.minY - 4.0 * catScale - sin(phase + CGFloat(index)) * 1.1
                    NSColor(srgbRed: 0.15, green: 0.64, blue: 1, alpha: alpha).setFill()
                    NSBezierPath(ovalIn: NSRect(x: px - dotR, y: py - dotR, width: dotR * 2, height: dotR * 2)).fill()
                }
            }
        }

        drawCat(
            in: cg,
            footCenter: CGPoint(x: catX, y: trackRect.minY + 1.5),
            scale: catScale,
            phase: reduceMotion ? 0 : phase,
            sitting: sitting,
            facingLeft: facingLeft,
            darkMode: isDark
        )
    }

    private func drawCat(
        in cg: CGContext,
        footCenter: CGPoint,
        scale s: CGFloat,
        phase: CGFloat,
        sitting: Bool,
        facingLeft: Bool,
        darkMode: Bool
    ) {
        cg.saveGState()
        let stride = sitting ? 0 : sin(phase)
        let bounce = sitting ? 0 : -abs(sin(phase)) * 2.1 * s
        cg.translateBy(x: footCenter.x, y: footCenter.y + bounce)
        cg.scaleBy(x: facingLeft ? -s : s, y: s)

        let fur = NSColor(srgbRed: 0.12, green: 0.13, blue: 0.16, alpha: 1)
        let furSheen = NSColor(srgbRed: 0.26, green: 0.28, blue: 0.34, alpha: 0.45)
        let rim = darkMode ? NSColor.white.withAlphaComponent(0.30) : NSColor.black.withAlphaComponent(0.08)
        let eyeYellow = NSColor(srgbRed: 1, green: 0.81, blue: 0.08, alpha: 1)
        let pupil = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1)

        // Tail
        let tailWag = sitting ? sin(phase) * 1.5 : cos(phase) * 2.8
        let tail = NSBezierPath()
        tail.move(to: NSPoint(x: -9.5, y: -7.5))
        tail.curve(to: NSPoint(x: -16.5, y: -15.5 + tailWag),
                   controlPoint1: NSPoint(x: -15.5, y: -7.5),
                   controlPoint2: NSPoint(x: -18.0, y: -11.5 + tailWag * 0.6))
        tail.lineCapStyle = .round
        if darkMode {
            NSColor.white.withAlphaComponent(0.24).setStroke()
            tail.lineWidth = 4.3
            tail.stroke()
        }
        fur.setStroke()
        tail.lineWidth = 3.1
        tail.stroke()

        func drawLeg(from start: NSPoint, to end: NSPoint) {
            let leg = NSBezierPath()
            leg.move(to: start)
            leg.line(to: end)
            leg.lineWidth = 3.3
            leg.lineCapStyle = .round
            fur.setStroke()
            leg.stroke()
        }

        if sitting {
            drawLeg(from: NSPoint(x: -6, y: -5), to: NSPoint(x: -7, y: -1.5))
            drawLeg(from: NSPoint(x: 2.5, y: -5), to: NSPoint(x: 4.5, y: -1.5))
        } else {
            let backSwing = -stride * 4.4
            let frontSwing = stride * 4.4
            drawLeg(from: NSPoint(x: -6.5, y: -5.5), to: NSPoint(x: -7.5 - backSwing * 0.7, y: -1.2 - max(0, -stride) * 1.6))
            drawLeg(from: NSPoint(x: 2.5, y: -5.5), to: NSPoint(x: 3.5 - frontSwing * 0.7, y: -1.2 - max(0, stride) * 1.6))
            drawLeg(from: NSPoint(x: -5.0, y: -5.5), to: NSPoint(x: -6.5 + backSwing, y: -1.0 - max(0, stride) * 1.8))
            drawLeg(from: NSPoint(x: 3.5, y: -5.5), to: NSPoint(x: 5.5 + frontSwing, y: -1.0 - max(0, -stride) * 1.8))
        }

        // Body
        cg.saveGState()
        cg.rotate(by: sitting ? -0.18 : stride * 0.08)
        let bodyRect = sitting
            ? NSRect(x: -10.5, y: -13.5, width: 15.5, height: 11.5)
            : NSRect(x: -11.0, y: -12.5, width: 17.5, height: 9.2)
        let body = NSBezierPath(ovalIn: bodyRect)
        fur.setFill()
        body.fill()
        rim.setStroke()
        body.lineWidth = 0.8
        body.stroke()
        cg.restoreGState()

        // Head & rounded triangular ears matching FoldBar icon
        let headCX: CGFloat = sitting ? 1.5 : 5.5
        let headCY: CGFloat = sitting ? -15.5 : -13.8
        let headR: CGFloat = 7.4

        func ear(base1: NSPoint, tip: NSPoint, base2: NSPoint) -> NSBezierPath {
            let p = NSBezierPath()
            p.move(to: base1)
            p.curve(to: tip, controlPoint1: NSPoint(x: (base1.x + tip.x) / 2, y: (base1.y + tip.y) / 2 - 0.8), controlPoint2: tip)
            p.curve(to: base2, controlPoint1: tip, controlPoint2: NSPoint(x: (base2.x + tip.x) / 2, y: (base2.y + tip.y) / 2 - 0.8))
            p.close()
            return p
        }
        for earPath in [
            ear(base1: NSPoint(x: headCX - 5.8, y: headCY - 3.5),
                tip: NSPoint(x: headCX - 5.2, y: headCY - 11.6),
                base2: NSPoint(x: headCX - 0.6, y: headCY - 6.4)),
            ear(base1: NSPoint(x: headCX + 0.5, y: headCY - 6.4),
                tip: NSPoint(x: headCX + 5.0, y: headCY - 11.4),
                base2: NSPoint(x: headCX + 5.8, y: headCY - 3.6))
        ] {
            fur.setFill()
            earPath.fill()
            rim.setStroke()
            earPath.lineWidth = 0.75
            earPath.stroke()
        }

        let head = NSBezierPath(ovalIn: NSRect(x: headCX - headR * 1.06, y: headCY - headR * 0.94,
                                               width: headR * 2.12, height: headR * 1.88))
        fur.setFill()
        head.fill()
        rim.setStroke()
        head.lineWidth = 0.8
        head.stroke()

        furSheen.setFill()
        NSBezierPath(ovalIn: NSRect(x: headCX - 4.2, y: headCY - 5.6, width: 6.5, height: 2.6)).fill()

        func drawEye(cx: CGFloat, cy: CGFloat, r: CGFloat) {
            eyeYellow.setFill()
            NSBezierPath(ovalIn: NSRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)).fill()
            let pr = r * 0.58
            let px = cx + r * 0.22
            let py = cy + r * 0.02
            pupil.setFill()
            NSBezierPath(ovalIn: NSRect(x: px - pr, y: py - pr, width: pr * 2, height: pr * 2)).fill()
            let cr = r * 0.24
            NSColor.white.setFill()
            NSBezierPath(ovalIn: NSRect(x: px + pr * 0.12 - cr / 2, y: py - pr * 0.42 - cr / 2, width: cr, height: cr)).fill()
        }
        drawEye(cx: headCX + 0.5, cy: headCY + 0.2, r: 2.7)
        drawEye(cx: headCX + 5.0, cy: headCY + 0.3, r: 2.35)

        cg.restoreGState()
    }
}

private struct ReleaseNotesView: View {
    let notes: [String]
    let releasePage: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(notes.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("•").foregroundStyle(Color.accentColor)
                    Text(verbatim: notes[index])
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(notes[index])
                }
            }
            Link(destination: releasePage) {
                Text("查看完整更新内容 ↗").foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
            .tint(.blue)
            .padding(.top, 3)
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Centered borderless Liquid Glass floating card unifying check, offer, download, verify, ready, and errors.
@MainActor
final class UpdateProgressPanel: NSPanel {
    enum Phase: Equatable {
        case checking
        case available(GitHubRelease, current: String)
        case upToDate(current: String)
        case checkFailed
        case downloading(tagName: String, progress: DownloadProgress)
        case ready(tagName: String, file: URL)
        case downloadFailed(tagName: String)
    }

    private var onStartDownload: (@MainActor (GitHubRelease) -> Void)?
    private var onSkip: (@MainActor (String) -> Void)?
    private var onRetryCheck: (@MainActor () -> Void)?
    private var onCancel: (@MainActor () -> Void)?
    private var onOpenFile: (@MainActor (URL) -> Void)?
    private var onOpenReleasePage: (@MainActor () -> Void)?
    private var onClose: (@MainActor () -> Void)?
    private var holdsActivation = false
    private(set) var phase: Phase

    private let titleLabel = NSTextField(labelWithString: "")
    private let percentLabel = NSTextField(labelWithString: "")
    private let versionBadge = NSHostingView(rootView: VersionBubble(text: ""))
    private var notesView: NSView?
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let guideLabel = NSTextField(labelWithString: "")
    private(set) var catProgress = CatProgressView(frame: .zero)
    private let skipButton = NSButton(title: "跳过此版本", target: nil, action: nil)
    private let primaryButton = PillButton()
    private let secondaryButton = PillButton()

    init(
        initialPhase: Phase = .checking,
        onStartDownload: @escaping @MainActor (GitHubRelease) -> Void = { _ in },
        onSkip: @escaping @MainActor (String) -> Void = { _ in },
        onRetryCheck: @escaping @MainActor () -> Void = {},
        onCancel: @escaping @MainActor () -> Void = {},
        onOpenFile: @escaping @MainActor (URL) -> Void = { file in
            if !NSWorkspace.shared.open(file) {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
        },
        onOpenReleasePage: @escaping @MainActor () -> Void = {
            NSWorkspace.shared.open(URL(string: "https://github.com/zqxsober/FoldBar/releases/latest")!)
        },
        onClose: @escaping @MainActor () -> Void
    ) {
        self.phase = initialPhase
        self.onStartDownload = onStartDownload
        self.onSkip = onSkip
        self.onRetryCheck = onRetryCheck
        self.onCancel = onCancel
        self.onOpenFile = onOpenFile
        self.onOpenReleasePage = onOpenReleasePage
        self.onClose = onClose
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 356, height: 178),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        level = .floating
        isFloatingPanel = true
        isMovableByWindowBackground = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        title = "FoldBar 更新"

        let cornerRadius: CGFloat = 20
        let material: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            material = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            material = effect
        }
        material.wantsLayer = true
        material.layer?.cornerRadius = cornerRadius
        material.layer?.cornerCurve = .continuous
        material.layer?.masksToBounds = true
        contentView = material

        let container = buildContentView(size: NSSize(width: 356, height: 178))
        container.frame = material.bounds
        container.autoresizingMask = [.width, .height]
        if #available(macOS 26.0, *), let glass = material as? NSGlassEffectView {
            glass.contentView = container
        } else {
            material.subviews = [container]
        }

        apply(phase: initialPhase)
        center()
    }

    override var canBecomeKey: Bool { true }

    private func buildContentView(size: NSSize) -> NSView {
        let view = FlippedView(frame: NSRect(origin: .zero, size: size))

        titleLabel.font = .systemFont(ofSize: 14.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.frame = NSRect(x: 20, y: 18, width: 244, height: 20)
        view.addSubview(titleLabel)

        percentLabel.font = .monospacedDigitSystemFont(ofSize: 13.5, weight: .semibold)
        percentLabel.textColor = .systemBlue
        percentLabel.alignment = .right
        percentLabel.frame = NSRect(x: 266, y: 19, width: 70, height: 18)
        view.addSubview(percentLabel)

        versionBadge.isHidden = true
        view.addSubview(versionBadge)

        subtitleLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.frame = NSRect(x: 20, y: 42, width: 316, height: 18)
        view.addSubview(subtitleLabel)

        catProgress = CatProgressView(frame: NSRect(x: 20, y: 62, width: 316, height: 42))
        view.addSubview(catProgress)

        guideLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        guideLabel.textColor = .secondaryLabelColor
        guideLabel.lineBreakMode = .byTruncatingTail
        guideLabel.frame = NSRect(x: 20, y: 108, width: 316, height: 16)
        view.addSubview(guideLabel)

        skipButton.isBordered = false
        skipButton.target = self
        skipButton.action = #selector(skipClicked)
        skipButton.attributedTitle = NSAttributedString(string: "跳过此版本", attributes: [
            .foregroundColor: NSColor.secondaryLabelColor,
            .font: NSFont.systemFont(ofSize: 11.5, weight: .regular)
        ])
        skipButton.frame = NSRect(x: 16, y: 134, width: 74, height: 28)
        skipButton.isHidden = true
        view.addSubview(skipButton)

        primaryButton.target = self
        primaryButton.action = #selector(primaryClicked)
        primaryButton.isPrimary = true
        primaryButton.frame = NSRect(x: 164, y: 134, width: 92, height: 28)
        view.addSubview(primaryButton)

        secondaryButton.target = self
        secondaryButton.action = #selector(secondaryClicked)
        secondaryButton.isPrimary = false
        secondaryButton.keyEquivalent = "\u{1b}"
        secondaryButton.frame = NSRect(x: 264, y: 134, width: 72, height: 28)
        view.addSubview(secondaryButton)

        return view
    }

    func show(activate: Bool = true) {
        if activate {
            if !holdsActivation {
                holdsActivation = true
                AppActivation.begin()
            } else {
                NSApp.activate()
            }
            makeKeyAndOrderFront(nil)
        } else {
            orderFrontRegardless()
        }
    }

    func transition(to newPhase: Phase, activate: Bool = false) {
        apply(phase: newPhase)
        if activate {
            show(activate: true)
        }
    }

    private func apply(phase newPhase: Phase) {
        phase = newPhase
        notesView?.removeFromSuperview()
        notesView = nil
        catProgress.isHidden = false
        var buttonY: CGFloat = 134
        titleLabel.frame.size.width = 244
        percentLabel.isHidden = true
        versionBadge.isHidden = true
        guideLabel.isHidden = true
        skipButton.isHidden = true
        primaryButton.isHidden = true
        primaryButton.keyEquivalent = ""
        secondaryButton.isHidden = true
        secondaryButton.keyEquivalent = "\u{1b}"

        switch newPhase {
        case .checking:
            titleLabel.stringValue = "正在检查更新…"
            subtitleLabel.stringValue = "正在连接 GitHub 获取最新版本"
            subtitleLabel.textColor = .secondaryLabelColor
            catProgress.setMode(.checking)
            secondaryButton.isHidden = false
            secondaryButton.setLabel("取消")
            secondaryButton.frame = NSRect(x: 270, y: 134, width: 66, height: 28)

        case let .available(release, current):
            titleLabel.stringValue = "发现 FoldBar \(release.tagName)"
            versionBadge.rootView = VersionBubble(text: "当前 v\(current)")
            let size = versionBadge.fittingSize
            versionBadge.frame = NSRect(x: 336 - size.width, y: 28 - size.height / 2, width: size.width, height: size.height)
            titleLabel.frame.size.width = versionBadge.frame.minX - titleLabel.frame.minX - 6
            versionBadge.isHidden = false
            subtitleLabel.textColor = .secondaryLabelColor
            let notes = release.releaseNotes
            if notes.isEmpty {
                subtitleLabel.stringValue = "可继续使用当前版本，或立即下载新版安装包。"
                catProgress.setMode(.available)
            } else {
                subtitleLabel.stringValue = "本次更新"
                catProgress.stopAnimating()
                catProgress.isHidden = true
                let content = NSHostingView(rootView: ReleaseNotesView(notes: notes, releasePage: release.releasePage))
                content.frame = NSRect(x: 20, y: 65, width: 316, height: 108)
                catProgress.superview?.addSubview(content)
                notesView = content
                buttonY = content.frame.maxY + 16
            }
            skipButton.isHidden = false
            primaryButton.isHidden = false
            primaryButton.setLabel("下载安装包")
            primaryButton.keyEquivalent = "\r"
            primaryButton.frame = NSRect(x: 164, y: 134, width: 92, height: 28)
            secondaryButton.isHidden = false
            secondaryButton.setLabel("稍后提醒")
            secondaryButton.frame = NSRect(x: 264, y: 134, width: 72, height: 28)

        case let .upToDate(current):
            titleLabel.stringValue = "已是最新版本"
            subtitleLabel.stringValue = "当前版本 FoldBar v\(current) 已是最新"
            subtitleLabel.textColor = .systemGreen
            catProgress.setMode(.upToDate)
            primaryButton.isHidden = false
            primaryButton.setLabel("好")
            primaryButton.keyEquivalent = "\r"
            primaryButton.frame = NSRect(x: 270, y: 134, width: 66, height: 28)

        case .checkFailed:
            titleLabel.stringValue = "检查更新失败"
            subtitleLabel.stringValue = "暂时无法获取 GitHub 发布信息，请稍后重试。"
            subtitleLabel.textColor = .secondaryLabelColor
            catProgress.setMode(.failed)
            primaryButton.isHidden = false
            primaryButton.setLabel("重试")
            primaryButton.keyEquivalent = "\r"
            primaryButton.frame = NSRect(x: 194, y: 134, width: 66, height: 28)
            secondaryButton.isHidden = false
            secondaryButton.setLabel("关闭")
            secondaryButton.frame = NSRect(x: 268, y: 134, width: 68, height: 28)

        case let .downloading(tagName, progress):
            titleLabel.stringValue = progress.verifying ? "正在校验 FoldBar \(tagName)" : "正在下载 FoldBar \(tagName)"
            percentLabel.stringValue = progress.percentText
            percentLabel.isHidden = progress.percentText.isEmpty
            subtitleLabel.stringValue = progress.summary
            subtitleLabel.textColor = .secondaryLabelColor
            secondaryButton.isHidden = false
            secondaryButton.setLabel("取消")
            secondaryButton.frame = NSRect(x: 270, y: 134, width: 66, height: 28)
            if progress.verifying {
                catProgress.setMode(.verifying)
            } else if progress.received <= 0 {
                catProgress.setMode(.connecting)
            } else if let fraction = progress.fraction {
                catProgress.setMode(.downloading(fraction))
            } else {
                catProgress.setMode(.connecting)
            }

        case let .ready(tagName, _):
            titleLabel.stringValue = "FoldBar \(tagName) 已就绪"
            subtitleLabel.stringValue = "SHA-256 校验通过"
            subtitleLabel.textColor = .systemGreen
            guideLabel.stringValue = "打开镜像后退出 FoldBar，将新版拖入「应用程序」。"
            guideLabel.isHidden = false
            catProgress.setMode(.ready)
            primaryButton.isHidden = false
            primaryButton.setLabel("打开安装包")
            primaryButton.keyEquivalent = "\r"
            primaryButton.frame = NSRect(x: 164, y: 134, width: 92, height: 28)
            secondaryButton.isHidden = false
            secondaryButton.setLabel("稍后安装")
            secondaryButton.frame = NSRect(x: 264, y: 134, width: 72, height: 28)

        case .downloadFailed:
            titleLabel.stringValue = "下载或校验失败"
            subtitleLabel.stringValue = "当前版本未改动，可前往 GitHub 查看正式版安装包。"
            subtitleLabel.textColor = .secondaryLabelColor
            catProgress.setMode(.failed)
            primaryButton.isHidden = false
            primaryButton.setLabel("查看发布页")
            primaryButton.keyEquivalent = "\r"
            primaryButton.frame = NSRect(x: 164, y: 134, width: 92, height: 28)
            secondaryButton.isHidden = false
            secondaryButton.setLabel("关闭")
            secondaryButton.frame = NSRect(x: 264, y: 134, width: 72, height: 28)
        }

        let height = buttonY + 44
        if frame.height != height {
            setFrame(NSRect(x: frame.minX, y: frame.midY - height / 2, width: frame.width, height: height), display: true)
        }
        skipButton.frame.origin.y = buttonY
        primaryButton.frame.origin.y = buttonY
        secondaryButton.frame.origin.y = buttonY
    }

    override func cancelOperation(_ sender: Any?) {
        secondaryClicked()
    }

    @objc func skipClicked() {
        guard case let .available(release, _) = phase else { return }
        let skip = onSkip
        closeAndRelease()
        skip?(release.tagName)
    }

    @objc func primaryClicked() {
        switch phase {
        case let .available(release, _):
            onStartDownload?(release)
        case .upToDate:
            closeAndRelease()
        case .checkFailed:
            onRetryCheck?()
        case let .ready(_, file):
            // Closing the panel terminates the update helper.
            onOpenFile?(file)
            closeAndRelease()
        case .downloadFailed:
            let openPage = onOpenReleasePage
            closeAndRelease()
            openPage?()
        case .checking, .downloading:
            break
        }
    }

    @objc func secondaryClicked() {
        switch phase {
        case .checking, .downloading:
            let cancel = onCancel
            onCancel = nil
            cancel?()
            closeAndRelease()
        case .available, .upToDate, .checkFailed, .ready, .downloadFailed:
            closeAndRelease()
        }
    }

    func closeAndRelease() {
        guard let finish = onClose else { return }
        onClose = nil
        onStartDownload = nil
        onSkip = nil
        onRetryCheck = nil
        onCancel = nil
        onOpenFile = nil
        onOpenReleasePage = nil
        catProgress.stopAnimating()
        orderOut(nil)
        contentView = nil
        if holdsActivation {
            holdsActivation = false
            AppActivation.end()
        }
        finish()
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class PillButton: NSButton {
    var isPrimary = false { didSet { updateStyle() } }
    private var labelText = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    func setLabel(_ text: String) {
        labelText = text
        title = text
        updateStyle()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStyle()
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    private func updateStyle() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.cornerRadius = max(13, bounds.height / 2)
        let bg: NSColor = isPrimary
            ? .systemBlue
            : (isDark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.07))
        let fg: NSColor = isPrimary ? .white : .labelColor
        layer?.backgroundColor = bg.cgColor
        attributedTitle = NSAttributedString(string: labelText, attributes: [
            .foregroundColor: fg,
            .font: NSFont.systemFont(ofSize: 12, weight: isPrimary ? .semibold : .medium)
        ])
    }
}

// Host the entire interactive update lifecycle (check -> offer -> download -> verify -> ready)
// in a short-lived child process so the main daemon stays free of Liquid Glass / NSAlert caches.
@MainActor
final class UpdateProgressSession {
    enum LaunchMode: Equatable {
        case check(currentVersion: String)
        case offer(release: GitHubRelease, currentVersion: String, activate: Bool)
    }

    enum Event: Equatable {
        case ready
        case checked(available: Bool)
        case skip(String)

        func encodedLine() -> Data {
            let text: String
            switch self {
            case .ready: text = "ready"
            case let .checked(available): text = "checked:\(available)"
            case let .skip(tag): text = "skip:\(tag)"
            }
            return Data((text + "\n").utf8)
        }

        static func decode(_ line: String) -> Event? {
            if line == "ready" { return .ready }
            if line == "checked:true" { return .checked(available: true) }
            if line == "checked:false" { return .checked(available: false) }
            if line.hasPrefix("skip:") {
                let tag = String(line.dropFirst("skip:".count))
                return tag.isEmpty ? nil : .skip(tag)
            }
            return nil
        }
    }

    static let argument = "--foldbar-update"

    static var isUpdateProcess: Bool {
        CommandLine.arguments.dropFirst().first == argument
    }

    private enum State { case starting, ready, local, closed }

    private let process = Process()
    private let lifetime = Pipe()
    private let timeout = AutoCollapseScheduler()
    private let mode: LaunchMode
    private let onEvent: @MainActor (Event) -> Void
    private let onClose: @MainActor () -> Void
    private var state = State.starting
    private var localFlow: Flow?
    var localPanel: UpdateProgressPanel? { localFlow?.panel }
    var isChildReady: Bool { state == .ready }
    var isOpen: Bool { state != .closed }

    init(
        mode: LaunchMode,
        onEvent: @escaping @MainActor (Event) -> Void = { _ in },
        onClose: @escaping @MainActor () -> Void
    ) {
        self.mode = mode
        self.onEvent = onEvent
        self.onClose = onClose
    }

    func start(
        timeoutSeconds: Double = 3,
        launchProcess: (Process) throws -> Void = { try $0.run() },
        fallbackStarter: (@MainActor (LaunchMode, @escaping @MainActor (Event) -> Void, @escaping @MainActor () -> Void) -> Flow)? = nil
    ) {
        let arguments: [String]
        switch mode {
        case let .check(currentVersion):
            arguments = [Self.argument, "check", currentVersion]
        case let .offer(release, currentVersion, activate):
            guard let asset = try? release.universalAsset() else {
                showFallback(reason: "missing universal asset metadata", starter: fallbackStarter)
                return
            }
            arguments = [Self.argument, "offer", currentVersion, release.tagName, asset.digest,
                         asset.size.map(String.init) ?? "0", String(activate),
                         release.releaseNotes.map { "- " + $0 }.joined(separator: "\n")]
        }

        let events = Pipe()
        process.executableURL = Bundle.main.executableURL?.resolvingSymlinksInPath()
        process.arguments = arguments
        process.standardInput = lifetime
        process.standardOutput = events
        do {
            try launchProcess(process)
        } catch {
            showFallback(reason: error.localizedDescription, starter: fallbackStarter)
            return
        }
        timeout.schedule(after: timeoutSeconds) { [weak self] in
            self?.showFallback(reason: "startup timed out", starter: fallbackStarter)
        }
        let output = events.fileHandleForReading
        Task { [weak self] in
            defer { try? output.close() }
            do {
                for try await line in output.bytes.lines {
                    guard let self, let event = Event.decode(line) else { continue }
                    if event == .ready, self.state == .starting {
                        self.state = .ready
                        self.timeout.cancel()
                    } else if self.state == .ready {
                        self.onEvent(event)
                    }
                }
            } catch {
                NSLog("FoldBar: update window connection failed: %@", error.localizedDescription)
            }
            guard let self else { return }
            switch self.state {
            case .starting:
                self.showFallback(reason: "child exited before showing update window", starter: fallbackStarter)
            case .ready:
                self.close()
            case .local, .closed:
                break
            }
        }
    }

    func bringToFront() {
        if let localPanel {
            localPanel.show(activate: true)
            return
        }
        guard state == .ready, process.isRunning else { return }
        NSRunningApplication(processIdentifier: process.processIdentifier)?.activate()
    }

    private func showFallback(
        reason: String,
        starter: (@MainActor (LaunchMode, @escaping @MainActor (Event) -> Void, @escaping @MainActor () -> Void) -> Flow)?
    ) {
        guard state == .starting else { return }
        state = .local
        timeout.cancel()
        try? lifetime.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        NSLog("FoldBar: opening update window in process: %@", reason)
        let make = starter ?? Self.startInProcess
        localFlow = make(mode, onEvent) { [weak self] in self?.close() }
    }

    func close() {
        guard state != .closed else { return }
        let previous = state
        state = .closed
        timeout.cancel()
        if previous != .local { try? lifetime.fileHandleForWriting.close() }
        if previous == .starting && process.isRunning { process.terminate() }
        localFlow?.cancelAndClose()
        localFlow = nil
        onClose()
    }

    @MainActor
    final class Flow {
        let panel: UpdateProgressPanel
        private var currentTask: Task<Void, Never>?

        init(panel: UpdateProgressPanel) {
            self.panel = panel
        }

        func setTask(_ task: Task<Void, Never>) {
            currentTask?.cancel()
            currentTask = task
        }

        func cancelTask() {
            currentTask?.cancel()
            currentTask = nil
        }

        func cancelAndClose() {
            cancelTask()
            panel.closeAndRelease()
        }
    }

    static func startInProcess(
        mode: LaunchMode,
        send: @escaping @MainActor (Event) -> Void,
        onClose: @escaping @MainActor () -> Void
    ) -> Flow {
        var holder: Flow?

        func beginDownload(_ release: GitHubRelease, on panel: UpdateProgressPanel) {
            let expected = (try? release.universalAsset())?.size
            panel.transition(to: .downloading(
                tagName: release.tagName,
                progress: DownloadProgress(received: 0, expected: expected, verifying: false)
            ))
            let task = Task { @MainActor [weak panel] in
                do {
                    let folder = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask,
                                                             appropriateFor: nil, create: true)
                    let targetPanel = panel
                    let file = try await release.download(to: folder) { [weak targetPanel] progress in
                        Task { @MainActor in
                            targetPanel?.transition(to: .downloading(tagName: release.tagName, progress: progress))
                        }
                    }
                    guard !Task.isCancelled else { return }
                    panel?.transition(to: .ready(tagName: release.tagName, file: file), activate: true)
                } catch is CancellationError {
                    return
                } catch let error as URLError where error.code == .cancelled {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    panel?.transition(to: .downloadFailed(tagName: release.tagName), activate: true)
                }
            }
            holder?.setTask(task)
        }

        func beginCheck(currentVersion: String, on panel: UpdateProgressPanel) {
            panel.transition(to: .checking)
            let task = Task { @MainActor [weak panel] in
                do {
                    let release = try await GitHubRelease.latest()
                    guard !Task.isCancelled else { return }
                    let available = try release.isUpdate(current: currentVersion, skipped: nil)
                    send(.checked(available: available))
                    if available {
                        panel?.transition(to: .available(release, current: currentVersion))
                    } else {
                        panel?.transition(to: .upToDate(current: currentVersion))
                    }
                } catch is CancellationError {
                    return
                } catch let error as URLError where error.code == .cancelled {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    panel?.transition(to: .checkFailed)
                }
            }
            holder?.setTask(task)
        }

        let initialPhase: UpdateProgressPanel.Phase
        let shouldActivate: Bool
        switch mode {
        case .check:
            initialPhase = .checking
            shouldActivate = true
        case let .offer(release, currentVersion, activate):
            initialPhase = .available(release, current: currentVersion)
            shouldActivate = activate
        }

        let panel = UpdateProgressPanel(
            initialPhase: initialPhase,
            onStartDownload: { release in
                guard let panel = holder?.panel else { return }
                beginDownload(release, on: panel)
            },
            onSkip: { tag in send(.skip(tag)) },
            onRetryCheck: {
                guard case let .check(currentVersion) = mode, let panel = holder?.panel else { return }
                beginCheck(currentVersion: currentVersion, on: panel)
            },
            onCancel: { holder?.cancelTask() },
            onClose: {
                holder?.cancelTask()
                onClose()
            }
        )
        let flow = Flow(panel: panel)
        holder = flow
        panel.show(activate: shouldActivate)

        if case let .check(currentVersion) = mode {
            beginCheck(currentVersion: currentVersion, on: panel)
        }
        return flow
    }

    static func showChildPanel() throws -> Flow {
        guard CommandLine.arguments.count >= 4,
              let parent = NSRunningApplication(processIdentifier: getppid())?.executableURL,
              parent.resolvingSymlinksInPath() == Bundle.main.executableURL?.resolvingSymlinksInPath() else {
            throw CocoaError(.executableNotLoadable)
        }
        let subcommand = CommandLine.arguments[2]
        let currentVersion = CommandLine.arguments[3]
        _ = try GitHubRelease.version(currentVersion)

        let mode: LaunchMode
        switch subcommand {
        case "check":
            guard CommandLine.arguments.count == 4 else { throw CocoaError(.executableNotLoadable) }
            mode = .check(currentVersion: currentVersion)
        case "offer":
            guard CommandLine.arguments.count == 9 else { throw CocoaError(.executableNotLoadable) }
            let tagName = CommandLine.arguments[4]
            let digest = CommandLine.arguments[5]
            let rawSize = Int64(CommandLine.arguments[6]) ?? 0
            let activate = CommandLine.arguments[7] == "true"
            let version = try GitHubRelease.version(tagName).map(String.init).joined(separator: ".")
            guard digest.hasPrefix("sha256:") else { throw CocoaError(.executableNotLoadable) }
            let release = GitHubRelease(
                tagName: tagName,
                draft: false,
                prerelease: false,
                assets: [.init(name: "FoldBar-\(version)-universal.dmg", digest: digest, size: rawSize > 0 ? rawSize : nil)],
                body: CommandLine.arguments[8]
            )
            mode = .offer(release: release, currentVersion: currentVersion, activate: activate)
        default:
            throw CocoaError(.executableNotLoadable)
        }

        let flow = startInProcess(mode: mode, send: { event in
            try? FileHandle.standardOutput.write(contentsOf: event.encodedLine())
        }, onClose: {
            NSApp.terminate(nil)
        })
        FileHandle.standardInput.readabilityHandler = { [weak flow] input in
            guard input.availableData.isEmpty else { return }
            input.readabilityHandler = nil
            DispatchQueue.main.async { [weak flow] in flow?.cancelAndClose() }
        }
        guard flow.panel.isVisible else {
            flow.cancelTask()
            FileHandle.standardInput.readabilityHandler = nil
            throw CocoaError(.executableNotLoadable)
        }
        try FileHandle.standardOutput.write(contentsOf: Event.ready.encodedLine())
        return flow
    }
}

@MainActor
final class UpdateChecker {
    private let defaults = UserDefaults.standard
    private let lastCheck = "lastUpdateCheck"
    private let skipped = "skippedUpdateTag"
    private(set) var updateAvailable = false
    private var checking = false
    private var session: UpdateProgressSession?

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
        if let session, session.isOpen {
            if manually { session.bringToFront() }
            return
        }
        guard let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            return
        }
        if manually {
            startSession(mode: .check(currentVersion: current))
            return
        }
        guard !checking else { return }
        checking = true
        Task {
            defer { checking = false }
            do {
                let release = try await GitHubRelease.latest()
                let available = try release.isUpdate(current: current, skipped: defaults.string(forKey: skipped))
                updateAvailable = available
                defaults.set(Date(), forKey: lastCheck)
                if available, self.session == nil {
                    startSession(mode: .offer(release: release, currentVersion: current, activate: false))
                }
            } catch {
                // Silent on background check failure.
            }
        }
    }

    private func startSession(mode: UpdateProgressSession.LaunchMode) {
        let next = UpdateProgressSession(mode: mode, onEvent: { [weak self] event in
            self?.handleEvent(event)
        }, onClose: { [weak self] in
            self?.session = nil
        })
        session = next
        next.start()
    }

    private func handleEvent(_ event: UpdateProgressSession.Event) {
        switch event {
        case .ready:
            break
        case let .checked(available):
            updateAvailable = available
            defaults.set(Date(), forKey: lastCheck)
        case let .skip(tag):
            updateAvailable = false
            defaults.set(tag, forKey: skipped)
        }
    }
}
