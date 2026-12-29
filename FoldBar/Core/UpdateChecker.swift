import AppKit
import CryptoKit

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

struct GitHubRelease: Decodable, Sendable {
    struct Asset: Decodable, Sendable {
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

// Vector running FoldBar black cat progress track (zero bundled image assets).
@MainActor
final class CatProgressView: NSView {
    enum Mode: Equatable {
        case connecting
        case downloading(Double)
        case verifying
        case ready
        case failed
    }

    private(set) var mode: Mode = .connecting
    private var displayedProgress: CGFloat = 0.08
    private var targetProgress: CGFloat = 0.08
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
        case .connecting:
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
            phase += mode == .verifying ? 0.14 : 0.42
            if phase > .pi * 200 { phase -= .pi * 200 }
        }
        switch mode {
        case .connecting:
            displayedProgress = reduceMotion ? 0.10 : (0.10 + 0.045 * sin(phase * 0.45))
        case .downloading:
            displayedProgress += (targetProgress - displayedProgress) * 0.25
            if abs(targetProgress - displayedProgress) < 0.002 { displayedProgress = targetProgress }
        case .verifying, .ready:
            displayedProgress = 1
        case .failed:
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

        let trackColor = isDark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.10)
        trackColor.setFill()
        NSBezierPath(roundedRect: trackRect, xRadius: radius, yRadius: radius).fill()

        let clamped = min(1, max(0, displayedProgress))
        let catScale: CGFloat = 1.02
        let minRunX = trackRect.minX + 14 * catScale
        let maxRunX = trackRect.maxX - 11 * catScale
        let catX = minRunX + (maxRunX - minRunX) * clamped
        let fillWidth = max(trackHeight, min(trackRect.width, catX - trackRect.minX + 4))
        let fillRect = NSRect(x: trackRect.minX, y: trackRect.minY, width: fillWidth, height: trackHeight)

        cg.saveGState()
        NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius).addClip()
        let colors: [NSColor]
        switch mode {
        case .failed:
            colors = [NSColor.systemRed.withAlphaComponent(0.75), NSColor.systemOrange.withAlphaComponent(0.75)]
        case .ready:
            colors = [NSColor(srgbRed: 0.04, green: 0.48, blue: 1, alpha: 1),
                      NSColor(srgbRed: 0.20, green: 0.76, blue: 0.98, alpha: 1)]
        default:
            colors = [NSColor(srgbRed: 0.04, green: 0.48, blue: 1, alpha: 1),
                      NSColor(srgbRed: 0.22, green: 0.72, blue: 1, alpha: 1)]
        }
        NSGradient(colors: colors)?.draw(in: fillRect, angle: 0)
        cg.restoreGState()

        let sitting = mode == .verifying || mode == .ready || mode == .failed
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

        drawCat(
            in: cg,
            footCenter: CGPoint(x: catX, y: trackRect.minY + 1.5),
            scale: catScale,
            phase: reduceMotion ? 0 : phase,
            sitting: sitting,
            darkMode: isDark
        )
    }

    private func drawCat(
        in cg: CGContext,
        footCenter: CGPoint,
        scale s: CGFloat,
        phase: CGFloat,
        sitting: Bool,
        darkMode: Bool
    ) {
        cg.saveGState()
        let stride = sitting ? 0 : sin(phase)
        let bounce = sitting ? 0 : -abs(sin(phase)) * 2.1 * s
        cg.translateBy(x: footCenter.x, y: footCenter.y + bounce)
        cg.scaleBy(x: s, y: s)

        let fur = NSColor(srgbRed: 0.12, green: 0.13, blue: 0.16, alpha: 1)
        let furSheen = NSColor(srgbRed: 0.26, green: 0.28, blue: 0.34, alpha: 0.45)
        let rim = darkMode ? NSColor.white.withAlphaComponent(0.30) : NSColor.black.withAlphaComponent(0.08)
        let eyeYellow = NSColor(srgbRed: 1, green: 0.81, blue: 0.08, alpha: 1)
        let pupil = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1)

        // Tail
        let tailWag = sitting ? sin(phase) * 1.4 : cos(phase) * 2.8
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

// Centered borderless Liquid Glass floating card (Option C) unifying download, verify, ready, and failure.
@MainActor
final class UpdateProgressPanel: NSPanel {
    enum Phase: Equatable {
        case downloading(DownloadProgress)
        case ready(URL)
        case failed
    }

    private let tagName: String
    private var onCancel: (@MainActor () -> Void)?
    private var onOpenFile: (@MainActor (URL) -> Void)?
    private var onOpenReleasePage: (@MainActor () -> Void)?
    private var onClose: (@MainActor () -> Void)?
    private var holdsActivation = false
    private(set) var phase: Phase

    private let titleLabel = NSTextField(labelWithString: "")
    private let percentLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let guideLabel = NSTextField(labelWithString: "")
    private(set) var catProgress = CatProgressView(frame: .zero)
    private let primaryButton = PillButton()
    private let secondaryButton = PillButton()

    init(
        tagName: String,
        onCancel: @escaping @MainActor () -> Void,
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
        self.tagName = tagName
        self.onCancel = onCancel
        self.onOpenFile = onOpenFile
        self.onOpenReleasePage = onOpenReleasePage
        self.onClose = onClose
        self.phase = .downloading(DownloadProgress(received: 0, expected: nil, verifying: false))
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

        apply(phase: phase)
        center()
    }

    override var canBecomeKey: Bool { true }

    private func buildContentView(size: NSSize) -> NSView {
        let view = FlippedView(frame: NSRect(origin: .zero, size: size))

        titleLabel.font = .systemFont(ofSize: 14.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.frame = NSRect(x: 20, y: 18, width: 258, height: 20)
        view.addSubview(titleLabel)

        percentLabel.font = .monospacedDigitSystemFont(ofSize: 13.5, weight: .semibold)
        percentLabel.textColor = .systemBlue
        percentLabel.alignment = .right
        percentLabel.frame = NSRect(x: 276, y: 19, width: 60, height: 18)
        view.addSubview(percentLabel)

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

    func show() {
        if !holdsActivation {
            holdsActivation = true
            AppActivation.begin()
        } else {
            NSApp.activate()
        }
        makeKeyAndOrderFront(nil)
    }

    func update(_ progress: DownloadProgress) {
        apply(phase: .downloading(progress))
    }

    func markReady(file: URL) {
        apply(phase: .ready(file))
        NSApp.activate()
        makeKeyAndOrderFront(nil)
    }

    func markFailed() {
        apply(phase: .failed)
        NSApp.activate()
        makeKeyAndOrderFront(nil)
    }

    private func apply(phase newPhase: Phase) {
        phase = newPhase
        switch newPhase {
        case let .downloading(progress):
            titleLabel.stringValue = progress.verifying ? "正在校验 FoldBar \(tagName)" : "正在下载 FoldBar \(tagName)"
            percentLabel.stringValue = progress.percentText
            subtitleLabel.stringValue = progress.summary
            subtitleLabel.textColor = .secondaryLabelColor
            guideLabel.stringValue = ""
            guideLabel.isHidden = true
            primaryButton.isHidden = true
            primaryButton.keyEquivalent = ""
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
        case .ready:
            titleLabel.stringValue = "FoldBar \(tagName) 已就绪"
            percentLabel.stringValue = ""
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
        case .failed:
            titleLabel.stringValue = "下载或校验失败"
            percentLabel.stringValue = ""
            subtitleLabel.stringValue = "当前版本未改动，可前往 GitHub 查看正式版安装包。"
            subtitleLabel.textColor = .secondaryLabelColor
            guideLabel.stringValue = ""
            guideLabel.isHidden = true
            catProgress.setMode(.failed)
            primaryButton.isHidden = false
            primaryButton.setLabel("查看发布页")
            primaryButton.keyEquivalent = "\r"
            primaryButton.frame = NSRect(x: 164, y: 134, width: 92, height: 28)
            secondaryButton.isHidden = false
            secondaryButton.setLabel("关闭")
            secondaryButton.frame = NSRect(x: 264, y: 134, width: 72, height: 28)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        secondaryClicked()
    }

    @objc func primaryClicked() {
        switch phase {
        case let .ready(file):
            let openFile = onOpenFile
            closeAndRelease()
            openFile?(file)
        case .failed:
            let openPage = onOpenReleasePage
            closeAndRelease()
            openPage?()
        case .downloading:
            break
        }
    }

    @objc func secondaryClicked() {
        switch phase {
        case .downloading:
            let cancel = onCancel
            onCancel = nil
            cancel?()
            closeAndRelease()
        case .ready, .failed:
            closeAndRelease()
        }
    }

    func closeAndRelease() {
        guard let finish = onClose else { return }
        onClose = nil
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

// Host the update download + Liquid Glass card in a short-lived child process so
// downloads, Metal glass rendering, and CryptoKit never stay resident in the main daemon.
@MainActor
final class UpdateProgressSession {
    static let argument = "--foldbar-update"
    private static let readyLine = "ready"

    static var isUpdateProcess: Bool {
        CommandLine.arguments.dropFirst().first == argument
    }

    private enum State { case starting, ready, local, closed }

    private let process = Process()
    private let lifetime = Pipe()
    private let timeout = AutoCollapseScheduler()
    private let release: GitHubRelease
    private let onClose: @MainActor () -> Void
    private var state = State.starting
    private var localTask: Task<Void, Never>?
    private(set) var localPanel: UpdateProgressPanel?
    var isChildReady: Bool { state == .ready }
    var isOpen: Bool { state != .closed }

    init(release: GitHubRelease, onClose: @escaping @MainActor () -> Void) {
        self.release = release
        self.onClose = onClose
    }

    func start(
        timeoutSeconds: Double = 3,
        launchProcess: (Process) throws -> Void = { try $0.run() },
        fallbackStarter: (@MainActor (GitHubRelease, @escaping @MainActor () -> Void) -> (UpdateProgressPanel, Task<Void, Never>))? = nil
    ) {
        guard let asset = try? release.universalAsset() else {
            showFallback(reason: "missing universal asset metadata", starter: fallbackStarter)
            return
        }
        let events = Pipe()
        process.executableURL = Bundle.main.executableURL?.resolvingSymlinksInPath()
        process.arguments = [Self.argument, release.tagName, asset.digest, asset.size.map(String.init) ?? "0"]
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
                    guard let self else { break }
                    if line == Self.readyLine, self.state == .starting {
                        self.state = .ready
                        self.timeout.cancel()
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
            localPanel.show()
            return
        }
        guard state == .ready, process.isRunning else { return }
        NSRunningApplication(processIdentifier: process.processIdentifier)?.activate()
    }

    private func showFallback(
        reason: String,
        starter: (@MainActor (GitHubRelease, @escaping @MainActor () -> Void) -> (UpdateProgressPanel, Task<Void, Never>))?
    ) {
        guard state == .starting else { return }
        state = .local
        timeout.cancel()
        try? lifetime.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        NSLog("FoldBar: opening update window in process: %@", reason)
        let make = starter ?? Self.startInProcess
        let (panel, task) = make(release) { [weak self] in self?.close() }
        localPanel = panel
        localTask = task
    }

    func close() {
        guard state != .closed else { return }
        let previous = state
        state = .closed
        timeout.cancel()
        if previous != .local { try? lifetime.fileHandleForWriting.close() }
        if previous == .starting && process.isRunning { process.terminate() }
        localTask?.cancel()
        localTask = nil
        localPanel?.closeAndRelease()
        localPanel = nil
        onClose()
    }

    static func startInProcess(
        release: GitHubRelease,
        onClose: @escaping @MainActor () -> Void
    ) -> (UpdateProgressPanel, Task<Void, Never>) {
        var downloadTask: Task<Void, Never>?
        let panel = UpdateProgressPanel(
            tagName: release.tagName,
            onCancel: { downloadTask?.cancel() },
            onClose: {
                downloadTask?.cancel()
                onClose()
            }
        )
        panel.show()
        let task = Task { @MainActor [weak panel] in
            do {
                let folder = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask,
                                                         appropriateFor: nil, create: true)
                let targetPanel = panel
                let file = try await release.download(to: folder) { [weak targetPanel] progress in
                    Task { @MainActor in targetPanel?.update(progress) }
                }
                guard !Task.isCancelled else { return }
                panel?.markReady(file: file)
            } catch is CancellationError {
                return
            } catch let error as URLError where error.code == .cancelled {
                return
            } catch {
                guard !Task.isCancelled else { return }
                panel?.markFailed()
            }
        }
        downloadTask = task
        return (panel, task)
    }

    static func showChildPanel() throws -> UpdateProgressPanel {
        guard CommandLine.arguments.count == 5,
              let parent = NSRunningApplication(processIdentifier: getppid())?.executableURL,
              parent.resolvingSymlinksInPath() == Bundle.main.executableURL?.resolvingSymlinksInPath() else {
            throw CocoaError(.executableNotLoadable)
        }
        let tagName = CommandLine.arguments[2]
        let digest = CommandLine.arguments[3]
        let rawSize = Int64(CommandLine.arguments[4]) ?? 0
        let version = try GitHubRelease.version(tagName).map(String.init).joined(separator: ".")
        guard digest.hasPrefix("sha256:") else { throw CocoaError(.executableNotLoadable) }
        let assetName = "FoldBar-\(version)-universal.dmg"
        let release = GitHubRelease(
            tagName: tagName,
            draft: false,
            prerelease: false,
            assets: [.init(name: assetName, digest: digest, size: rawSize > 0 ? rawSize : nil)]
        )
        let (panel, task) = startInProcess(release: release, onClose: { NSApp.terminate(nil) })
        // Cancel and exit if parent closes the pipe (e.g. parent quits or crashes) while downloading.
        FileHandle.standardInput.readabilityHandler = { [weak panel] input in
            guard input.availableData.isEmpty else { return }
            input.readabilityHandler = nil
            DispatchQueue.main.async { [weak panel] in
                task.cancel()
                panel?.closeAndRelease()
            }
        }
        guard panel.isVisible else {
            task.cancel()
            FileHandle.standardInput.readabilityHandler = nil
            throw CocoaError(.executableNotLoadable)
        }
        try FileHandle.standardOutput.write(contentsOf: Data((readyLine + "\n").utf8))
        return panel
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
    private var downloadSession: UpdateProgressSession?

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
        if let downloadSession, downloadSession.isOpen {
            if manually { downloadSession.bringToFront() }
            return
        }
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
            let session = UpdateProgressSession(release: release) { [weak self] in
                self?.downloadSession = nil
            }
            downloadSession = session
            session.start()
        case .alertThirdButtonReturn:
            updateAvailable = false
            defaults.set(release.tagName, forKey: skipped)
        default:
            break
        }
    }
}
