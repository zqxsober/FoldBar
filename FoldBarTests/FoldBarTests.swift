import AppKit
import XCTest
@testable import FoldBar

final class UpdateCheckerTests: XCTestCase {
    func testReleaseNotesExcludeInstallationAndChecksum() throws {
        let json = ###"{"tag_name":"v1.0.11","draft":false,"prerelease":false,"assets":[],"body":"## 变更\r\n- 优化折叠\n* 调整设置\n## 安装与升级\n安装步骤\n## SHA-256\n校验码"}"###
        let release = try JSONDecoder().decode(GitHubRelease.self, from: Data(json.utf8))
        XCTAssertEqual(release.releaseNotes, ["优化折叠", "调整设置"])
    }

    func testReleaseSummaryUsesOnlyFourHeadlinesAndExactTag() {
        var release = GitHubRelease(tagName: "v1.0.11", draft: false, prerelease: false, assets: [])
        release.body = "- 前言\n## 本次更新\n- 一\n- 二\n## 更新详情\n- 详细描述"
        XCTAssertEqual(release.releaseNotes, ["一", "二"])
        release.body = "## 本次更新\n- 一\n- 二\n- 三\n- 四\n- 五"
        XCTAssertEqual(release.releaseNotes, ["一", "二", "三", "四"])
        XCTAssertEqual(release.releasePage.absoluteString, "https://github.com/zqxsober/FoldBar/releases/tag/v1.0.11")
    }

    func testNumericVersionsAndSkippedRelease() throws {
        let release = GitHubRelease(tagName: "v1.10.0", draft: false, prerelease: false, assets: [])
        XCTAssertTrue(try release.isUpdate(current: "1.9.9", skipped: nil))
        XCTAssertTrue(try release.isUpdate(current: "1.9.9", skipped: "v1.9.10"))
        XCTAssertFalse(try release.isUpdate(current: "1.9.9", skipped: "v1.10.0"))
        XCTAssertFalse(try release.isUpdate(current: "1.10.0", skipped: nil))
        XCTAssertFalse(try release.isUpdate(current: "2.0.0", skipped: nil))
    }

    func testIgnoresUnpublishedAndMalformedVersions() throws {
        for (draft, prerelease) in [(true, false), (false, true)] {
            let release = GitHubRelease(tagName: "v2.0.0", draft: draft, prerelease: prerelease, assets: [])
            XCTAssertFalse(try release.isUpdate(current: "1.0.0", skipped: nil))
        }
        for tag in ["v1.0.0-beta", "v2..0", "v1.0", "v1.0.0/../../"] {
            XCTAssertThrowsError(try GitHubRelease.version(tag))
        }
    }

    func testDownloadProgressFormattingAndClamping() {
        let connecting = DownloadProgress(received: 0, expected: 2_800_000, verifying: false)
        XCTAssertEqual(connecting.summary, "正在连接 GitHub…")
        XCTAssertEqual(connecting.percentText, "")

        let halfway = DownloadProgress(received: 1_400_000, expected: 2_800_000, verifying: false)
        XCTAssertEqual(halfway.fraction, 0.5)
        XCTAssertEqual(halfway.percentText, "50%")
        XCTAssertTrue(halfway.summary.hasPrefix("已下载 "))

        let clamped = DownloadProgress(received: 3_000_000, expected: 2_800_000, verifying: false)
        XCTAssertEqual(clamped.fraction, 1.0)
        XCTAssertEqual(clamped.percentText, "100%")

        let unknownTotal = DownloadProgress(received: 512_000, expected: nil, verifying: false)
        XCTAssertNil(unknownTotal.fraction)
        XCTAssertEqual(unknownTotal.percentText, "")
        XCTAssertTrue(unknownTotal.summary.hasPrefix("已下载 "))

        let verifying = DownloadProgress(received: 2_800_000, expected: 2_800_000, verifying: true)
        XCTAssertEqual(verifying.percentText, "100%")
        XCTAssertEqual(verifying.summary, "正在校验安装包完整性…")
    }

    func testUpdateSessionEventEncodingAndDecoding() {
        let events: [UpdateProgressSession.Event] = [.ready, .checked(available: true), .checked(available: false), .skip("v1.0.9")]
        for event in events {
            let line = String(decoding: event.encodedLine(), as: UTF8.self).trimmingCharacters(in: .newlines)
            XCTAssertEqual(UpdateProgressSession.Event.decode(line), event)
        }
        XCTAssertNil(UpdateProgressSession.Event.decode("skip:"))
        XCTAssertNil(UpdateProgressSession.Event.decode("unknown"))
    }

    @MainActor
    func testUpdateProgressPanelTransitionsAndActions() {
        let release = GitHubRelease(tagName: "v1.0.9", draft: false, prerelease: false, assets: [])
        let file = URL(fileURLWithPath: "/tmp/FoldBar-1.0.9-universal.dmg")
        var started: GitHubRelease?
        var retried = 0
        var opened: URL?
        var closed = 0

        let panel = UpdateProgressPanel(
            initialPhase: .checking,
            onStartDownload: { started = $0 },
            onSkip: { _ in XCTFail("Unexpected skip") },
            onRetryCheck: { retried += 1 },
            onCancel: { XCTFail("Unexpected cancel") },
            onOpenFile: {
                XCTAssertEqual(closed, 0, "The update helper terminates on close")
                opened = $0
            },
            onOpenReleasePage: { XCTFail("Unexpected release page") },
            onClose: { closed += 1 }
        )
        panel.show()
        XCTAssertTrue(AppActivation.isAllowed)
        if #available(macOS 26.0, *) {
            XCTAssertTrue(panel.contentView is NSGlassEffectView)
        } else {
            XCTAssertTrue(panel.contentView is NSVisualEffectView)
        }
        XCTAssertEqual(panel.catProgress.mode, .checking)

        panel.transition(to: .checkFailed)
        XCTAssertEqual(panel.catProgress.mode, .failed)
        panel.primaryClicked()
        XCTAssertEqual(retried, 1)

        panel.transition(to: .available(release, current: "1.0.8"))
        XCTAssertEqual(panel.catProgress.mode, .available)
        XCTAssertFalse(panel.catProgress.isHidden)
        let compactHeight = panel.frame.height
        var withNotes = release
        withNotes.body = "## 本次更新\n- 优化折叠"
        panel.transition(to: .available(withNotes, current: "1.0.8"))
        let summaryHeight = panel.frame.height
        withNotes.body = String(repeating: "- 新版功能说明\n", count: 40)
        panel.transition(to: .available(withNotes, current: "1.0.8"))
        XCTAssertTrue(panel.catProgress.isHidden)
        XCTAssertGreaterThan(panel.frame.height, compactHeight)
        XCTAssertEqual(panel.frame.height, summaryHeight)
        panel.primaryClicked()
        XCTAssertEqual(started, withNotes)

        panel.transition(to: .downloading(tagName: "v1.0.9", progress: DownloadProgress(received: 1_400_000, expected: 2_800_000, verifying: false)))
        XCTAssertEqual(panel.catProgress.mode, .downloading(0.5))
        XCTAssertFalse(panel.catProgress.isHidden)
        XCTAssertEqual(panel.frame.height, compactHeight)

        panel.transition(to: .downloading(tagName: "v1.0.9", progress: DownloadProgress(received: 2_800_000, expected: 2_800_000, verifying: true)))
        XCTAssertEqual(panel.catProgress.mode, .verifying)

        panel.transition(to: .ready(tagName: "v1.0.9", file: file))
        XCTAssertEqual(panel.catProgress.mode, .ready)
        panel.primaryClicked()
        XCTAssertEqual(opened, file)
        XCTAssertEqual(closed, 1)
        XCTAssertNil(panel.contentView)
        XCTAssertFalse(AppActivation.isAllowed)

        var skippedTag: String?
        let skipPanel = UpdateProgressPanel(
            initialPhase: .available(release, current: "1.0.8"),
            onSkip: { skippedTag = $0 },
            onClose: {}
        )
        skipPanel.show()
        skipPanel.skipClicked()
        XCTAssertEqual(skippedTag, "v1.0.9")
        XCTAssertFalse(AppActivation.isAllowed)

        var upToDateClosed = 0
        let upToDate = UpdateProgressPanel(initialPhase: .upToDate(current: "1.0.9"), onClose: { upToDateClosed += 1 })
        upToDate.show()
        XCTAssertEqual(upToDate.catProgress.mode, .upToDate)
        upToDate.primaryClicked()
        XCTAssertEqual(upToDateClosed, 1)
        XCTAssertFalse(AppActivation.isAllowed)

        var cancels = 0
        let cancelling = UpdateProgressPanel(initialPhase: .checking, onCancel: { cancels += 1 }, onClose: {})
        cancelling.show()
        cancelling.cancelOperation(nil)
        cancelling.cancelOperation(nil)
        XCTAssertEqual(cancels, 1)
        XCTAssertFalse(AppActivation.isAllowed)

        var openedPage = 0
        let failed = UpdateProgressPanel(
            initialPhase: .downloadFailed(tagName: "v1.0.9"),
            onOpenReleasePage: { openedPage += 1 },
            onClose: {}
        )
        failed.show()
        XCTAssertEqual(failed.catProgress.mode, .failed)
        failed.primaryClicked()
        XCTAssertEqual(openedPage, 1)
        XCTAssertFalse(AppActivation.isAllowed)
    }

    @MainActor
    func testUpdateProgressSessionChildDisplaysAndClosesOnParentDismiss() async throws {
        let release = GitHubRelease(
            tagName: "v1.0.9",
            draft: false,
            prerelease: false,
            assets: [.init(name: "FoldBar-1.0.9-universal.dmg",
                           digest: "sha256:0000000000000000000000000000000000000000000000000000000000000000",
                           size: 2_847_918)],
            body: "## 变更\n- 优化折叠"
        )
        for mode in [UpdateProgressSession.LaunchMode.check(currentVersion: "1.0.9"),
                     .offer(release: release, currentVersion: "1.0.8", activate: false)] {
            var closed = 0
            let session = UpdateProgressSession(mode: mode) { closed += 1 }
            defer { session.close() }
            var spawned: Process?
            session.start(launchProcess: { process in
                process.environment = ProcessInfo.processInfo.environment.filter {
                    !$0.key.hasPrefix("XCTest") && !$0.key.hasPrefix("DYLD_")
                }
                spawned = process
                try process.run()
            }, fallbackStarter: { _, _, done in
                XCTFail("Child update window should not fall back when launch succeeds")
                return UpdateProgressSession.Flow(panel: UpdateProgressPanel(onClose: done))
            })
            for _ in 0..<150 where !session.isChildReady {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(session.isChildReady)
            XCTAssertNil(session.localPanel)
            session.close()
            XCTAssertEqual(closed, 1)
            for _ in 0..<100 where spawned?.isRunning == true {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(spawned?.isRunning, false)
        }
    }

    @MainActor
    func testUpdateProgressSessionEventsAndFallbacks() async throws {
        var received: [UpdateProgressSession.Event] = []
        let eventSession = UpdateProgressSession(mode: .check(currentVersion: "1.0.8"), onEvent: { received.append($0) }, onClose: {})
        eventSession.start(launchProcess: { child in
            child.executableURL = URL(fileURLWithPath: "/usr/bin/printf")
            child.arguments = ["ready\\nchecked:true\\nskip:v1.0.9\\n"]
            try child.run()
        })
        for _ in 0..<100 where received.count < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(received, [.checked(available: true), .skip("v1.0.9")])

        var fallbacks = 0
        let makeFallback: @MainActor (
            UpdateProgressSession.LaunchMode,
            @escaping @MainActor (UpdateProgressSession.Event) -> Void,
            @escaping @MainActor () -> Void
        ) -> UpdateProgressSession.Flow = { _, _, done in
            fallbacks += 1
            let panel = UpdateProgressPanel(onClose: done)
            panel.show()
            return UpdateProgressSession.Flow(panel: panel)
        }

        let errSession = UpdateProgressSession(mode: .check(currentVersion: "1.0.8"), onClose: {})
        errSession.start(launchProcess: { _ in throw CocoaError(.executableNotLoadable) }, fallbackStarter: makeFallback)
        XCTAssertEqual(fallbacks, 1)
        XCTAssertNotNil(errSession.localPanel)
        errSession.close()

        for earlyExit in [true, false] {
            let expected = fallbacks + 1
            let session = UpdateProgressSession(mode: .check(currentVersion: "1.0.8"), onClose: {})
            session.start(timeoutSeconds: earlyExit ? 5 : 0.1, launchProcess: { child in
                child.executableURL = URL(fileURLWithPath: earlyExit ? "/usr/bin/false" : "/bin/sleep")
                child.arguments = earlyExit ? [] : ["5"]
                try child.run()
            }, fallbackStarter: makeFallback)
            for _ in 0..<100 where fallbacks < expected {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(fallbacks, expected)
            session.close()
        }
    }
}

@MainActor
final class AppInstanceTests: XCTestCase {
    func testLaunchTipPolicy() {
        let event = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: kAEOpenApplication,
                                           targetDescriptor: nil, returnID: -1, transactionID: 0)
        XCTAssertFalse(AppDelegate.isLoginLaunch(event))
        event.setParam(NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem), forKeyword: keyAEPropData)
        XCTAssertTrue(AppDelegate.isLoginLaunch(event))
        XCTAssertNil(LaunchTip.Kind.startup(login: true, needsGuide: true, recovered: true))
        XCTAssertEqual(LaunchTip.Kind.startup(login: false, needsGuide: true, recovered: true), .guide)
        XCTAssertEqual(LaunchTip.Kind.startup(login: false, needsGuide: false, recovered: true), .restored)
        XCTAssertEqual(LaunchTip.Kind.startup(login: false, needsGuide: false, recovered: false), .started)
        XCTAssertEqual(LaunchTip.Kind.guide.duration, 8)
        XCTAssertEqual(LaunchTip.Kind.reopened.duration, 3)
        XCTAssertTrue(AppDelegate.shouldSuppressActivation(isMainInstance: true, allowed: false))
        XCTAssertFalse(AppDelegate.shouldSuppressActivation(isMainInstance: true, allowed: true))
        XCTAssertFalse(AppDelegate.shouldSuppressActivation(isMainInstance: false, allowed: false))
        XCTAssertFalse(AppActivation.isAllowed)
        AppActivation.withAllowed {
            XCTAssertTrue(AppActivation.isAllowed)
        }
        XCTAssertFalse(AppActivation.isAllowed)
    }

    func testLaunchTipChildDisplaysAndDismissesCleanly() async throws {
        let screen = try XCTUnwrap(NSScreen.main)
        let barHeight = max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        let anchor = CGRect(x: screen.frame.midX, y: screen.frame.maxY - barHeight, width: 24, height: barHeight)
        let tip = LaunchTip()
        defer { tip.dismiss() }
        var shown = 0
        tip.show(.reopened, anchorRect: anchor, launch: { process in
            // Launch the actual executable without injecting the XCTest host.
            process.environment = ProcessInfo.processInfo.environment.filter {
                !$0.key.hasPrefix("XCTest") && !$0.key.hasPrefix("DYLD_")
            }
            try process.run()
        }, onShown: {
            shown += 1
        })
        for _ in 0..<150 where !tip.isChildReady {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(tip.isChildReady)
        XCTAssertEqual(shown, 1)
        tip.dismiss()
        XCTAssertFalse(tip.isChildReady)
    }

    func testLaunchTipLaunchFailureEarlyExitAndTimeoutDoNotMarkShown() async throws {
        let anchor = CGRect(x: 400, y: 800, width: 24, height: 24)
        let tip = LaunchTip()
        var shown = 0

        tip.show(.guide, anchorRect: anchor, launch: { _ in
            throw CocoaError(.executableNotLoadable)
        }, onShown: { shown += 1 })
        XCTAssertFalse(tip.isChildReady)
        XCTAssertEqual(shown, 0)

        for earlyExit in [true, false] {
            tip.show(.guide, anchorRect: anchor, timeoutSeconds: earlyExit ? 5 : 0.1, launch: { child in
                child.executableURL = URL(fileURLWithPath: earlyExit ? "/usr/bin/false" : "/bin/sleep")
                child.arguments = earlyExit ? [] : ["5"]
                try child.run()
            }, onShown: { shown += 1 })
            try await Task.sleep(for: .milliseconds(250))
            XCTAssertFalse(tip.isChildReady)
            XCTAssertEqual(shown, 0)
            tip.dismiss()
        }
    }

    func testAccessPromptChildDisplaysAndDismissesOnParentClose() async throws {
        let prompt = AccessPrompt()
        defer { prompt.dismiss() }
        var spawned: Process?
        var requests = 0
        prompt.show(launch: .existing, fallback: false, launchProcess: { process in
            process.environment = ProcessInfo.processInfo.environment.filter {
                !$0.key.hasPrefix("XCTest") && !$0.key.hasPrefix("DYLD_")
            }
            spawned = process
            try process.run()
        }, fallbackPresenter: { _, _ in
            XCTFail("Child access prompt should not fall back when launch succeeds")
            return false
        }, onRequestAccess: {
            requests += 1
        })
        for _ in 0..<150 where !prompt.isChildReady {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(prompt.isChildReady)
        XCTAssertTrue(prompt.isOpen)
        // Give runModal() a brief moment to enter the modal panel loop before EOF dismissal.
        try await Task.sleep(for: .milliseconds(100))
        prompt.dismiss()
        XCTAssertFalse(prompt.isOpen)
        for _ in 0..<100 where spawned?.isRunning == true {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(spawned?.isRunning, false)
        XCTAssertEqual(requests, 0)
    }

    func testAccessPromptActionAndFallbacks() async throws {
        XCTAssertEqual(AccessPrompt.alertCopy(launch: .first, fallback: false).title, "FoldBar 已在菜单栏运行")
        XCTAssertEqual(AccessPrompt.alertCopy(launch: .upgrade, fallback: false).title, "FoldBar 已更新，请重新授权")
        XCTAssertEqual(AccessPrompt.alertCopy(launch: .existing, fallback: true).title, "请手动打开系统设置")

        let prompt = AccessPrompt()
        var requests = 0
        prompt.show(launch: .existing, fallback: false, launchProcess: { child in
            child.executableURL = URL(fileURLWithPath: "/usr/bin/printf")
            child.arguments = ["ready\\nrequestAccess\\n"]
            try child.run()
        }, fallbackPresenter: { _, _ in
            XCTFail("Ready child must not trigger fallback")
            return false
        }, onRequestAccess: {
            requests += 1
        })
        for _ in 0..<100 where requests == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(requests, 1)
        XCTAssertFalse(prompt.isOpen)

        var fallbacks = 0
        prompt.show(launch: .first, fallback: false, launchProcess: { _ in
            throw CocoaError(.executableNotLoadable)
        }, fallbackPresenter: { launch, fallback in
            XCTAssertEqual(launch, .first)
            XCTAssertFalse(fallback)
            fallbacks += 1
            return true
        }, onRequestAccess: {
            requests += 1
        })
        XCTAssertEqual(fallbacks, 1)
        XCTAssertEqual(requests, 2)

        for earlyExit in [true, false] {
            let expectedFallbacks = fallbacks + 1
            prompt.show(launch: .upgrade, fallback: false, timeoutSeconds: earlyExit ? 5 : 0.1, launchProcess: { child in
                child.executableURL = URL(fileURLWithPath: earlyExit ? "/usr/bin/false" : "/bin/sleep")
                child.arguments = earlyExit ? [] : ["5"]
                try child.run()
            }, fallbackPresenter: { _, _ in
                fallbacks += 1
                return false
            })
            for _ in 0..<100 where fallbacks < expectedFallbacks {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(fallbacks, expectedFallbacks)
            prompt.dismiss()
        }
    }

    func testOnlyOneInstanceCanOwnStatusItemsUntilExit() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try XCTUnwrap(AppDelegate.acquireInstanceLock(at: url))
        XCTAssertNil(AppDelegate.acquireInstanceLock(at: url))
        try first.close()
        let restarted = try XCTUnwrap(AppDelegate.acquireInstanceLock(at: url))
        try restarted.close()
    }
}

@MainActor
final class NativeVisibilityTests: XCTestCase {
    private final class MockRestriction: MenuRestriction {
        var onActivate: (([String]) -> Void)?
        var reply: ((Bool) -> Void)?
        var invalidations = 0

        func activate(_ bundles: [String], completion: @escaping (Bool) -> Void) {
            reply = completion
            onActivate?(bundles)
        }

        func invalidate() { invalidations += 1 }
    }

    private func app(_ id: String, installed: Bool = true) -> NativeVisibility.App {
        .init(id: id, pid: 1, url: URL(fileURLWithPath: installed ? "/Applications/Test.app" : "/tmp/Test.app"))
    }

    func testMissingAccessExplainsWhereToGrantOnlyAfterUserAction() {
        var prompts = 0
        XCTAssertNotNil(NativeVisibility.accessError(trusted: false))
        XCTAssertNil(NativeVisibility.accessError(trusted: true) { prompts += 1 })
        XCTAssertEqual(prompts, 0)
        let message = NativeVisibility.accessError(trusted: false) { prompts += 1 }
        XCTAssertEqual(prompts, 1)
        let pane = ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
        ) ? "系统与App保护覆盖" : "设备控制和数据访问"
        XCTAssertTrue(message?.contains("隐私与安全 → \(pane)") == true)
    }

    func testPermissionRequestOpensPrivacyPaneEvenWithoutSystemPrompt() {
        var actions: [String] = []
        let opened = NativeVisibility.requestAccess(prompt: { options in
            XCTAssertEqual((options as NSDictionary)["AXTrustedCheckOptionPrompt"] as? Bool, true)
            actions.append("prompt")
            return false
        }, open: { url in
            actions.append(url.absoluteString)
            return true
        })
        XCTAssertTrue(opened)
        XCTAssertEqual(actions, ["prompt", "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"])
    }

    func testPermissionRequestReportsWhenSystemSettingsCannotOpen() {
        XCTAssertFalse(NativeVisibility.requestAccess(prompt: { _ in false }, open: { _ in false }))
    }

    func testOnlySystemApplicationsDirectoryQualifies() {
        XCTAssertTrue(NativeVisibility.isInstalled(URL(fileURLWithPath: "/Applications/Test/FoldBar.app")))
        for path in ["/tmp/FoldBar.app", "/Users/me/Applications/FoldBar.app", "/Applications-old/FoldBar.app"] {
            XCTAssertFalse(NativeVisibility.isInstalled(URL(fileURLWithPath: path)))
        }
    }

    func testOnlyAppsEntirelyLeftOfArrowAreRemoved() {
        let result = NativeVisibility.plan([
            (app("left"), [10, 20]), (app("right"), [150]), (app("split"), [50, 120]),
            (app("unknown"), nil), (app("own"), [15]), (app("com.apple.controlcenter"), [12]),
            (app("duplicate"), [40]), (app("duplicate"), [140])
        ], boundary: 100, ownID: "own")
        XCTAssertEqual(result, .allow(["com.apple.controlcenter", "duplicate", "own", "right", "split", "unknown"]))
    }

    func testOverflowKeepsConfirmedAppsHiddenUntilTheyMoveRight() {
        let previous: [pid_t: String] = [1: "hidden"]
        for positions: [CGFloat]? in [nil, []] {
            XCTAssertEqual(NativeVisibility.plan([(app("hidden"), positions), (app("unknown"), nil)],
                boundary: -365, ownID: "own", knownHidden: previous), .allow(["own", "unknown"]))
        }
        XCTAssertEqual(NativeVisibility.plan([(app("hidden"), [-300])], boundary: -365,
                                             ownID: "own", knownHidden: previous), .empty)
    }

    func testMenuBarCoordinatesForOffsetBuiltInDisplay() {
        let bar = NativeVisibility.menuBarFrame(screen: CGRect(x: -1440, y: 264, width: 1440, height: 932),
                                                primaryTop: 1332, height: 33)
        XCTAssertTrue(bar.contains(CGRect(x: -531, y: 138.5, width: 24, height: 24)))
        XCTAssertFalse(bar.contains(CGRect(x: 1837, y: 3, width: 24, height: 24)))
        XCTAssertFalse(bar.contains(CGRect(x: -531, y: 200, width: 24, height: 24)))
    }

    func testHiddenOrderUsesDraggedPositionsAndSkipsAmbiguousItems() {
        let order = NativeVisibility.orderedHiddenApps([
            (app("a"), [90]), (app("visible"), [120]), (app("multi"), [10, 30]),
            (app("z"), [20]), (app("busy"), nil)
        ], visible: ["visible", "busy"])
        XCTAssertEqual(order.map(\.id), ["z", "a"])
    }

    func testRestoreWorksFromRightAndStopsForMissingIcons() {
        let desired: [pid_t] = [3, 1, 2]
        let move = NativeVisibility.nextMove(current: [2, 1, 3], desired: desired)
        XCTAssertEqual(move?.source, 2)
        XCTAssertEqual(move?.target, 3)
        XCTAssertEqual(NativeVisibility.nextMove(current: [1, 3, 2], desired: desired)?.source, 1)
        XCTAssertNil(NativeVisibility.nextMove(current: desired, desired: desired))
        XCTAssertNil(NativeVisibility.nextMove(current: [1, 3], desired: desired))
    }

    func testEmptyGroupDoesNotApplySystemRestriction() {
        let plan = NativeVisibility.plan([(app("right"), [110]), (app("busy"), nil)], boundary: 100, ownID: "own")
        XCTAssertEqual(plan, .empty)
    }

    func testScanSkipsAppleQueriesAndRetainsAllResultsAcrossBatches() async {
        let apps = (0..<25).map { app("app-\($0)") } + [app("com.apple.controlcenter")]
        let snapshot = await NativeVisibility.scanPositions(apps) { _ in [CGFloat(15)] }
        XCTAssertEqual(snapshot.count, apps.count)
        XCTAssertEqual(snapshot.filter { $0.1 == nil }.map { $0.0.id }, ["com.apple.controlcenter"])
        XCTAssertEqual(NativeVisibility.plan(snapshot, boundary: 50, ownID: "own"),
                       .allow(["com.apple.controlcenter", "own"]))
    }

    func testUnkeepableRightSideAppForcesFallback() {
        let plan = NativeVisibility.plan([
            (app("left"), [20]), (app("outside", installed: false), [110])
        ], boundary: 100, ownID: "own")
        XCTAssertEqual(plan, .fallback)
    }

    func testSuccessfulRestrictionIsReleasedOnceOnExpand() async {
        let engine = NativeVisibility()
        let session = MockRestriction()
        let plan: NativeVisibility.Plan = await withCheckedContinuation { continuation in
            session.onActivate = { [weak session] ids in
                XCTAssertEqual(ids, ["own"])
                session?.reply?(true)
            }
            engine.begin(with: session, read: { .allow(["own"]) }) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(plan, .allow(["own"]))
        XCTAssertEqual(session.invalidations, 0)
        engine.expand()
        engine.expand()
        XCTAssertEqual(session.invalidations, 1)
    }

    func testRefusalReleasesSessionAndRequestsFallback() async {
        let engine = NativeVisibility()
        let session = MockRestriction()
        let plan: NativeVisibility.Plan = await withCheckedContinuation { continuation in
            session.onActivate = { [weak session] _ in session?.reply?(false) }
            engine.begin(with: session, read: { .allow(["own"]) }) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(plan, .fallback)
        XCTAssertEqual(session.invalidations, 1)
    }

    func testImmediateExpansionSkipsQueuedMenuBarScan() async {
        let engine = NativeVisibility()
        let session = MockRestriction()
        engine.begin(with: session, read: {
            XCTFail("Cancelled scans should not query applications")
            return .empty
        }) { _ in XCTFail("Cancelled scans should not finish a collapse") }
        engine.expand()
        await Task.yield()
        XCTAssertEqual(session.invalidations, 1)
    }

    func testLateCallbackAfterExpansionCannotCollapseAgain() async {
        let engine = NativeVisibility()
        let session = MockRestriction()
        await withCheckedContinuation { continuation in
            session.onActivate = { _ in continuation.resume() }
            engine.begin(with: session, read: { .allow(["own"]) }) { _ in XCTFail("Stale activation") }
        }
        engine.expand()
        session.reply?(true)
        XCTAssertEqual(session.invalidations, 1)
    }
}

@MainActor
final class SettingsStoreTests: XCTestCase {
    func testLaunchGuideIgnoresLegacyDisabledSwitch() {
        withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            defaults.set(false, forKey: "nativeHidingEnabled")
            XCTAssertEqual(settings.recordLaunch(version: "1.0.2"), .first)
            XCTAssertTrue(SettingsStore(defaults: defaults).needsGuide)
            settings.needsGuide = false
            XCTAssertEqual(settings.recordLaunch(version: "1.0.10"), .upgrade)
            XCTAssertFalse(settings.needsGuide)
            XCTAssertEqual(settings.recordLaunch(version: "1.0.10"), .existing)
        }
    }

    func testLegacyNativeOptInWithoutVersionHistory() {
        withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            defaults.set(true, forKey: "nativeHidingEnabled")
            XCTAssertEqual(settings.recordLaunch(version: "1.0.3"), .upgrade)
            XCTAssertEqual(settings.recordLaunch(version: "1.0.3"), .existing)
        }
    }

    func testDefaults() {
        withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            XCTAssertTrue(settings.autoCollapseEnabled)
            XCTAssertEqual(settings.autoCollapseSeconds, 5)
            XCTAssertEqual(settings.arrowStyle, .single)
            XCTAssertTrue(settings.savedSystemIconStates.isEmpty)
        }
    }

    func testPersistsAllSettingsAcrossStoreInstances() {
        withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            settings.autoCollapseEnabled = false
            settings.autoCollapseSeconds = 12
            settings.arrowStyle = .double
            settings.savedSystemIconStates = ["WiFi": 18, "Battery": 9]

            let reopened = SettingsStore(defaults: defaults)
            XCTAssertFalse(reopened.autoCollapseEnabled)
            XCTAssertEqual(reopened.autoCollapseSeconds, 12)
            XCTAssertEqual(reopened.arrowStyle, .double)
            XCTAssertEqual(reopened.savedSystemIconStates, ["WiFi": 18, "Battery": 9])
        }
    }

    func testClampsCountdownOnWriteAndRead() {
        withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            settings.autoCollapseSeconds = 0
            XCTAssertEqual(defaults.double(forKey: "autoCollapseSeconds"), 2)
            settings.autoCollapseSeconds = 50
            XCTAssertEqual(defaults.double(forKey: "autoCollapseSeconds"), 30)
            defaults.set(-100, forKey: "autoCollapseSeconds")
            XCTAssertEqual(settings.autoCollapseSeconds, 2)
            defaults.set(100, forKey: "autoCollapseSeconds")
            XCTAssertEqual(settings.autoCollapseSeconds, 30)
            settings.autoCollapseSeconds = .nan
            XCTAssertEqual(settings.autoCollapseSeconds, 5)
        }
    }

    func testLiveSettingsRedrawOnlyWhenAppearanceChanges() {
        withDefaults { defaults in
            let store = SettingsStore(defaults: defaults)
            XCTAssertFalse(store.apply(autoCollapse: false, seconds: 12, arrow: "single"))
            XCTAssertFalse(store.autoCollapseEnabled)
            XCTAssertEqual(store.autoCollapseSeconds, 12)
            XCTAssertTrue(store.apply(autoCollapse: false, seconds: 12, arrow: "double"))
            XCTAssertEqual(store.arrowStyle, .double)
        }
    }

    func testUnknownArrowValueFallsBackToSingle() {
        withDefaults { defaults in
            defaults.set("unknown", forKey: "arrowStyle")
            XCTAssertEqual(SettingsStore(defaults: defaults).arrowStyle, .single)
        }
    }
}

@MainActor
final class AutoCollapseSchedulerTests: XCTestCase {
    func testLateLoginItemsAndWindowVisibilityCoalesceIntoOneRetry() {
        var scheduled: [(Double, DispatchWorkItem)] = []
        let scheduler = AutoCollapseScheduler { scheduled.append(($0, $1)) }
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        var attempts = 0
        let retry = NativeStartupRetry(scheduler: scheduler, delay: 5, window: window) { attempts += 1 }
        retry.layoutChanged()
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        XCTAssertEqual(scheduled.map { $0.0 }, [5, 5, 5])
        XCTAssertTrue(scheduled.dropLast().allSatisfy { $0.1.isCancelled })
        scheduled.forEach { $0.1.perform() }
        retry.layoutChanged()
        XCTAssertEqual(scheduled.count, 3)
        XCTAssertEqual(attempts, 1)
    }

    func testUserActionReleasesStartupObservationAndCancelsRetry() {
        var scheduled: [DispatchWorkItem] = []
        let scheduler = AutoCollapseScheduler { _, work in scheduled.append(work) }
        var retry: NativeStartupRetry? = NativeStartupRetry(scheduler: scheduler, delay: 5, window: nil) {
            XCTFail("A user action superseded the startup retry")
        }
        let released = { [weak retry] in retry == nil }
        retry = nil
        scheduler.cancel()
        XCTAssertTrue(released())
        XCTAssertEqual(scheduled.count, 1)
        scheduled.forEach { $0.perform() }
    }

    func testNativeAccessRecoveryRestoresOnceAndStopsWhenDisabled() {
        var scheduled: [(Double, DispatchWorkItem)] = []
        let recovery = NativeAccessRecovery(scheduler: AutoCollapseScheduler { scheduled.append(($0, $1)) })
        var checks = 0
        var restores = 0
        recovery.start(available: { checks += 1; return checks > 60 }) { restores += 1 }
        for _ in 0..<60 { scheduled.last?.1.perform() }
        XCTAssertEqual(scheduled.last?.0, 15)
        XCTAssertEqual(restores, 0)
        scheduled.last?.1.perform()
        scheduled.last?.1.perform()
        XCTAssertEqual(restores, 1)
        XCTAssertEqual(scheduled.count, 61)
        recovery.start(available: { true }) { restores += 1 }
        recovery.cancel()
        scheduled.last?.1.perform()
        XCTAssertEqual(restores, 1)
    }

    func testSchedulesAtRequestedDelayAndRunsOnce() {
        var scheduled: [(Double, DispatchWorkItem)] = []
        let scheduler = AutoCollapseScheduler { scheduled.append(($0, $1)) }
        var calls = 0

        scheduler.schedule(after: 7) { calls += 1 }
        XCTAssertEqual(scheduled.map { $0.0 }, [7])
        XCTAssertEqual(calls, 0)

        scheduled[0].1.perform()
        scheduled[0].1.perform()
        XCTAssertEqual(calls, 1)
    }

    func testCancelPreventsPendingAction() {
        var work: DispatchWorkItem?
        let scheduler = AutoCollapseScheduler { _, item in work = item }
        scheduler.schedule(after: 5) { XCTFail("Cancelled action ran") }
        scheduler.cancel()
        XCTAssertEqual(work?.isCancelled, true)
        work?.perform()
        scheduler.cancel()
    }

    func testRescheduleCancelsPreviousActionAndKeepsLatest() {
        var scheduled: [DispatchWorkItem] = []
        let scheduler = AutoCollapseScheduler { _, item in scheduled.append(item) }
        var calls: [Int] = []

        scheduler.schedule(after: 5) { calls.append(1) }
        scheduler.schedule(after: 2) { calls.append(2) }
        XCTAssertTrue(scheduled[0].isCancelled)
        scheduled.forEach { $0.perform() }
        XCTAssertEqual(calls, [2])
    }

    func testActionCanScheduleTheNextAction() {
        var scheduled: [DispatchWorkItem] = []
        let scheduler = AutoCollapseScheduler { _, item in scheduled.append(item) }
        var calls: [Int] = []

        scheduler.schedule(after: 5) {
            calls.append(1)
            scheduler.schedule(after: 2) { calls.append(2) }
        }
        scheduled[0].perform()
        XCTAssertEqual(scheduled.count, 2)
        scheduled[1].perform()
        XCTAssertEqual(calls, [1, 2])
    }
}

@MainActor
final class SpacerFitterTests: XCTestCase {
    private let toggleFrame = CGRect(x: 200, y: 0, width: 24, height: 24)

    func testCompactItemsAreAssignedByPositionInEveryLaunchOrder() {
        let left = CGRect(x: 1590, y: 1300, width: 26, height: 34)
        let middle = CGRect(x: 1616, y: 1300, width: 16, height: 34)
        let right = CGRect(x: 1632, y: 1300, width: 38, height: 34)
        for frames in [[left, middle, right], [middle, left, right], [right, left, middle],
                       [left, right, middle], [middle, right, left], [right, middle, left]] {
            let order = StatusBarController.compactItemOrder(frames)
            XCTAssertEqual(order?.map { frames[$0] }, [left, middle, right])
        }
    }

    func testCompactItemsWaitForDistinctSettledFrames() {
        let left = CGRect(x: 100, y: 0, width: 26, height: 34)
        XCTAssertNil(StatusBarController.compactItemOrder([left, .zero, toggleFrame]))
        XCTAssertNil(StatusBarController.compactItemOrder([left, left, toggleFrame]))
        XCTAssertNil(StatusBarController.compactItemOrder([left, left.offsetBy(dx: 10, dy: 0), toggleFrame]))
    }

    func testRapidReversalsWriteOnlyFinalWidthsWithoutIntermediatePositions() throws {
        let layout = FitHarness(limit: 1527)
        layout.fit()
        layout.runPending()
        let fitted = try XCTUnwrap(layout.fitter.fittedLengths)
        let innerCount = layout.overflow.writes.count
        let outerCount = layout.spacer.writes.count

        for collapsed in [false, true, false, true] {
            layout.transition(to: collapsed, fitted: fitted, divider: 10)
            XCTAssertEqual(layout.overflow.length, collapsed ? fitted.overflow : 0)
            XCTAssertEqual(layout.spacer.length, collapsed ? fitted.spacer : 10)
        }
        XCTAssertEqual(Array(layout.overflow.writes.dropFirst(innerCount)), [0, fitted.overflow, 0, fitted.overflow])
        XCTAssertEqual(Array(layout.spacer.writes.dropFirst(outerCount)), [10, fitted.spacer, 10, fitted.spacer])
        XCTAssertTrue(layout.pending.isEmpty)
    }

    func testSingleSpacerSwitchesDirectlyWithOrWithoutDivider() throws {
        for divider: CGFloat in [0, 10] {
            let layout = FitHarness(limit: 480)
            layout.fit()
            layout.runPending()
            let fitted = try XCTUnwrap(layout.fitter.fittedLengths)
            XCTAssertEqual(fitted.spacer, 0)
            let innerCount = layout.overflow.writes.count
            let outerCount = layout.spacer.writes.count

            layout.transition(to: false, fitted: fitted, divider: divider)
            layout.transition(to: true, fitted: fitted, divider: divider)
            layout.validateRestoredLengths()
            layout.runPending()
            XCTAssertEqual(Array(layout.overflow.writes.dropFirst(innerCount)), [0, fitted.overflow])
            XCTAssertEqual(Array(layout.spacer.writes.dropFirst(outerCount)), divider == 0 ? [] : [divider, 0])
        }
    }

    func testFitWaitsForAllThreeItemsEvenWhenToggleIsReady() {
        let layout = FitHarness(limit: 1527)
        layout.ready = false
        layout.fit()
        XCTAssertEqual(layout.delays, [0.25])
        XCTAssertTrue(layout.overflow.writes.isEmpty)
        XCTAssertTrue(layout.spacer.writes.isEmpty)
        layout.ready = true
        layout.runPending()
        assertFits(layout)
        XCTAssertEqual(layout.failures, 0)
    }

    func testMissingItemReportsFailureOnceAndCancellationSuppressesFailure() {
        let layout = FitHarness(limit: 1527)
        layout.ready = false
        layout.fit()
        layout.fitter.cancel()
        layout.runPending()
        XCTAssertEqual(layout.failures, 0)
        layout.fit()
        layout.runPending()
        XCTAssertEqual(layout.failures, 1)
    }

    func testOuterItemMovingRightDuringSearchReportsFailure() {
        let layout = FitHarness(limit: 1527)
        layout.fit()
        layout.runNext()
        layout.runNext()
        layout.misplaceOuterItem = true
        layout.runPending()
        XCTAssertEqual(layout.spacer.length, 0)
        XCTAssertEqual(layout.failures, 1)
    }

    func testAcceptsBoundaryTouchingSpacerAndAlignmentTolerance() {
        XCTAssertTrue(accepts(CGRect(x: 100, y: 0, width: 100, height: 24)))
        XCTAssertTrue(accepts(CGRect(x: 100, y: 0, width: 112, height: 24)))
        XCTAssertTrue(accepts(CGRect(x: 88, y: 0, width: 100, height: 24)))
    }

    func testRejectsOverflowAndExcessAnchorGap() {
        XCTAssertFalse(accepts(CGRect(x: 100, y: 0, width: 113, height: 24)))
        XCTAssertFalse(accepts(CGRect(x: 87, y: 0, width: 100, height: 24)))
    }

    func testRejectsInvertedEmptyAndUndersizedFrames() {
        XCTAssertFalse(accepts(CGRect(x: 200, y: 0, width: 8, height: 24), length: 8))
        XCTAssertFalse(accepts(.zero, length: 0))
        XCTAssertFalse(SpacerFitter.isAccepted(
            spacerFrame: CGRect(x: -100, y: 0, width: 100, height: 24), toggleFrame: .zero,
            requestedLength: 100
        ))
        XCTAssertFalse(accepts(CGRect(x: 101, y: 0, width: 99, height: 24)))
    }

    func testAcceptsAlignmentWithNonzeroAnchorGap() {
        let spacer = CGRect(x: 84, y: 0, width: 100, height: 24)
        XCTAssertTrue(accepts(spacer, anchorGap: 16))
        XCTAssertFalse(accepts(spacer))
    }

    func testMaximumSingleItemLengthCapsWideDisplay() {
        XCTAssertEqual(SpacerFitter.maximumSingleItemLength(
            anchorFrame: CGRect(x: 1750, y: 0, width: 24, height: 24),
            screenFrame: CGRect(x: 0, y: 0, width: 2368, height: 900), auxiliaryTopRightArea: nil
        ), 1065)
    }

    func testMaximumSingleItemLengthUsesRightEdgeOfNotch() {
        XCTAssertEqual(SpacerFitter.maximumSingleItemLength(
            anchorFrame: CGRect(x: 1280, y: 875, width: 24, height: 24),
            screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            auxiliaryTopRightArea: CGRect(x: 800, y: 875, width: 640, height: 25)
        ), 480)
    }

    func testMaximumSingleItemLengthFloorsAndClampsOnNegativeCoordinates() {
        let screen = CGRect(x: -1920, y: -850, width: 1920, height: 1080)
        XCTAssertEqual(SpacerFitter.maximumSingleItemLength(
            anchorFrame: CGRect(x: -1250.25, y: 200, width: 24, height: 24),
            screenFrame: screen, auxiliaryTopRightArea: nil
        ), 669)
        XCTAssertEqual(SpacerFitter.maximumSingleItemLength(
            anchorFrame: CGRect(x: -1930, y: 200, width: 24, height: 24),
            screenFrame: screen, auxiliaryTopRightArea: nil
        ), 0)
    }

    func testRelayFitsWithinFourteenPointsOfWideDisplayLimit() {
        let layout = FitHarness(limit: 1527)
        layout.fit()
        layout.runPending()

        XCTAssertEqual(layout.overflow.length, 1065)
        XCTAssertGreaterThanOrEqual(layout.spacer.length, 448)
        assertFits(layout)
        XCTAssertTrue(layout.delays.allSatisfy { $0 == 0.08 })
        XCTAssertTrue(layout.overflow.writes.allSatisfy { $0 <= 1065 })
        XCTAssertTrue(layout.spacer.writes.allSatisfy { $0 <= 609 })
    }

    func testRelayAcceptsOccludedSecondStageAtMenuBoundary() {
        let layout = FitHarness(limit: 1527)
        layout.screenFrame.origin.x = 147
        layout.fit()
        layout.runPending()

        XCTAssertEqual(layout.overflow.length, 1065)
        XCTAssertEqual(layout.spacer.length, 462)
        XCTAssertTrue(layout.leftmostSpacerIsOccluded)
    }

    func testRestoredWidthsDoNotRestartSearchWhenTheyStillFit() throws {
        let layout = FitHarness(limit: 1527)
        layout.fit()
        layout.runPending()
        let fitted = try XCTUnwrap(layout.fitter.fittedLengths)
        XCTAssertEqual(fitted.overflow, layout.overflow.length)
        XCTAssertEqual(fitted.spacer, layout.spacer.length)
        let overflowWrites = layout.overflow.writes
        let spacerWrites = layout.spacer.writes

        layout.validateRestoredLengths()
        layout.runPending()
        XCTAssertEqual(layout.overflow.writes, overflowWrites)
        XCTAssertEqual(layout.spacer.writes, spacerWrites)
    }

    func testRestoredWidthsAreRecalculatedWhenSpaceShrinks() throws {
        let layout = FitHarness(limit: 1527)
        layout.fit()
        layout.runPending()
        layout.limit = 740
        layout.validateRestoredLengths()
        layout.runPending()
        assertFits(layout)
        let fitted = try XCTUnwrap(layout.fitter.fittedLengths)
        XCTAssertEqual(fitted.overflow, layout.overflow.length)
        XCTAssertEqual(fitted.spacer, 0)
    }

    func testOnlyOccludedRestoredSpacerCanKeepItsLastVisibleOrigin() {
        var layout = SpacerFitter.Layout(
            spacerFrame: CGRect(x: 198, y: 0, width: 390, height: 24),
            anchorFrame: CGRect(x: 551, y: 0, width: 1081, height: 24),
            screenFrame: CGRect(x: 0, y: 0, width: 2368, height: 900), auxiliaryTopRightArea: nil
        )
        XCTAssertFalse(layout.acceptsRestored(374))
        layout.isOccluded = true
        XCTAssertTrue(layout.acceptsRestored(374))
        XCTAssertFalse(layout.accepts(374))
        XCTAssertFalse(layout.acceptsRestored(400))
    }

    func testOccludedOuterSpacerCanKeepItsOriginInsideTheWidenedInnerSpacer() {
        var layout = SpacerFitter.Layout(
            spacerFrame: CGRect(x: 1670, y: 0, width: 469, height: 29),
            anchorFrame: CGRect(x: 631, y: 0, width: 1081, height: 29),
            screenFrame: CGRect(x: 0, y: 0, width: 2368, height: 900), auxiliaryTopRightArea: nil
        )
        XCTAssertFalse(layout.acceptsRestored(453, anchorExpanded: true))
        layout.isOccluded = true
        XCTAssertTrue(layout.acceptsRestored(453, anchorExpanded: true))
        XCTAssertFalse(layout.acceptsRestored(453))
        XCTAssertFalse(layout.accepts(453))
        let inverted = SpacerFitter.Layout(
            spacerFrame: CGRect(x: 1712, y: 0, width: 469, height: 29),
            anchorFrame: layout.anchorFrame, screenFrame: layout.screenFrame,
            auxiliaryTopRightArea: nil, isOccluded: true
        )
        XCTAssertFalse(inverted.acceptsRestored(453, anchorExpanded: true))
    }

    func testNotchShortCircuitsSecondStageAndAcceptsOccludedBoundary() {
        let layout = FitHarness(limit: 480)
        layout.screenFrame.size.width = 1440
        layout.toggleFrame.origin.x = 1280
        layout.auxiliaryTopRightArea = CGRect(x: 800, y: 875, width: 640, height: 25)
        layout.fit()
        layout.runPending()

        XCTAssertEqual(layout.overflow.writes, [480])
        XCTAssertEqual(layout.overflow.frame.minX, 800)
        XCTAssertTrue(layout.leftmostSpacerIsOccluded)
        XCTAssertEqual(layout.spacer.length, 0)
        XCTAssertEqual(layout.spacer.writes, [0])
        XCTAssertEqual(layout.delays, [0.08, 0.08, 0.08])

        layout.refit()
        layout.runPending()
        XCTAssertEqual(layout.overflow.writes, [480])
        XCTAssertEqual(layout.spacer.writes, [0])
    }

    func testSearchStopsAfterBoundedProbesWhenNothingFits() {
        let layout = FitHarness(limit: 0)
        layout.toggleFrame.origin.x = 30_000
        layout.screenFrame.size.width = 40_000
        layout.fit()
        layout.runPending()

        XCTAssertEqual(layout.overflow.writes.filter { $0 > 0 }.count, 10)
        XCTAssertEqual(layout.failures, 1)
        XCTAssertEqual(layout.overflow.length, 0)
        XCTAssertEqual(layout.spacer.writes, [0])
    }

    func testCancelDuringFirstStagePreventsFurtherWrites() throws {
        let layout = FitHarness(limit: 1527)
        layout.fit()
        layout.runNext()
        XCTAssertGreaterThan(layout.overflow.length, 0)
        XCTAssertEqual(layout.spacer.length, 0)

        try assertCancellationStopsWrites(layout)
    }

    func testCancelDuringSecondStagePreventsFurtherWrites() throws {
        let layout = FitHarness(limit: 1527)
        layout.fit()
        layout.runNext()
        layout.runNext()
        layout.runNext()
        XCTAssertGreaterThan(layout.spacer.length, 0)

        try assertCancellationStopsWrites(layout)
    }

    func testNewFitSupersedesPendingSecondStageProbe() throws {
        let layout = FitHarness(limit: 1527)
        layout.fit()
        layout.runNext()
        layout.runNext()
        layout.runNext()
        XCTAssertGreaterThan(layout.spacer.length, 0)
        let superseded = try XCTUnwrap(layout.pending.first)

        layout.limit = 740
        layout.fit()
        let overflowWrites = layout.overflow.writes
        let spacerWrites = layout.spacer.writes
        XCTAssertTrue(superseded.isCancelled)
        superseded.perform()
        XCTAssertEqual(layout.overflow.writes, overflowWrites)
        XCTAssertEqual(layout.spacer.writes, spacerWrites)
        layout.runPending()
        XCTAssertEqual(layout.spacer.length, 0)
        assertFits(layout)
    }

    func testDebouncedRefitRestoresLeftmostSpacerAfterOneRejectedProbe() throws {
        let layout = FitHarness(limit: 1527)
        layout.fit()
        layout.runPending()
        let overflowWrites = layout.overflow.writes
        let spacerWrites = layout.spacer.writes
        let length = layout.spacer.length
        let delayCount = layout.delays.count

        layout.refit()
        let superseded = try XCTUnwrap(layout.pending.first)
        layout.refit()
        XCTAssertTrue(superseded.isCancelled)
        layout.runPending()

        XCTAssertEqual(Array(layout.delays.dropFirst(delayCount)), [0.15, 0.15, 0.08])
        XCTAssertEqual(layout.overflow.writes, overflowWrites)
        XCTAssertEqual(Array(layout.spacer.writes.dropFirst(spacerWrites.count)), [length + 32, length])
        assertFits(layout)
    }

    func testRefitProbesOverflowSpacerWhenSecondStageIsZero() {
        let layout = FitHarness(limit: 740)
        layout.fit()
        layout.runPending()
        let overflow = layout.overflow
        let spacerWrites = layout.spacer.writes
        XCTAssertEqual(layout.spacer.length, 0)

        layout.refit()
        layout.runPending()

        XCTAssertEqual(layout.failures, 0)
        XCTAssertEqual(Array(layout.overflow.writes.dropFirst(overflow.writes.count)), [
            overflow.length + 32, overflow.length
        ])
        XCTAssertEqual(layout.spacer.writes, spacerWrites)
        assertFits(layout)
    }

    func testRefitRunsFullRelayWhenAppMenuShrinksAvailableSpace() {
        let layout = FitHarness(limit: 1527)
        layout.fit()
        layout.runPending()
        let overflowWrites = layout.overflow.writes.count
        let spacerWrites = layout.spacer.writes.count

        layout.limit = 740
        layout.refit()
        layout.runPending()

        XCTAssertEqual(Array(layout.overflow.writes.dropFirst(overflowWrites).prefix(2)), [0, 1065])
        XCTAssertEqual(layout.spacer.writes.dropFirst(spacerWrites).first, 0)
        XCTAssertEqual(layout.spacer.length, 0)
        assertFits(layout)
    }

    func testRefitRunsFullRelayWhenOnlySecondStageOverflows() {
        let layout = FitHarness(limit: 1527)
        layout.fit()
        layout.runPending()
        let overflowWrites = layout.overflow.writes.count
        let spacerWrites = layout.spacer.writes.count

        layout.limit = 1400
        layout.refit()
        layout.runPending()

        XCTAssertEqual(Array(layout.overflow.writes.dropFirst(overflowWrites)), [0, 1065])
        XCTAssertEqual(layout.spacer.writes.dropFirst(spacerWrites).first, 0)
        assertFits(layout)
    }

    func testRefitRunsFullRelayWhenAppMenuGrowsAvailableSpace() {
        let layout = FitHarness(limit: 1527)
        layout.fit()
        layout.runPending()
        let overflowWrites = layout.overflow.writes.count
        let spacerWrites = layout.spacer.writes.count
        let length = layout.spacer.length

        layout.limit = 1580
        layout.refit()
        layout.runPending()

        XCTAssertEqual(Array(layout.overflow.writes.dropFirst(overflowWrites).prefix(2)), [0, 1065])
        XCTAssertEqual(Array(layout.spacer.writes.dropFirst(spacerWrites).prefix(2)), [length + 32, 0])
        XCTAssertGreaterThan(layout.spacer.length, length)
        assertFits(layout)
    }

    func testColdLaunchRetriesStopAfterFourDelays() {
        let layout = FitHarness(limit: 1527)
        layout.toggleFrame = .zero
        layout.fit()
        layout.runPending()

        XCTAssertEqual(layout.delays, [0.25, 0.25, 0.25, 0.25])
        XCTAssertTrue(layout.overflow.writes.isEmpty)
        XCTAssertEqual(layout.spacer.writes, [0])
    }

    func testColdLaunchRetriesUntilToggleFrameAppears() {
        let layout = FitHarness(limit: 1527)
        let toggleFrame = layout.toggleFrame
        layout.toggleFrame = .zero
        layout.fit()
        XCTAssertEqual(layout.delays, [0.25])
        XCTAssertTrue(layout.overflow.writes.isEmpty)
        XCTAssertTrue(layout.spacer.writes.isEmpty)

        layout.toggleFrame = toggleFrame
        layout.runPending()
        XCTAssertEqual(layout.delays.dropFirst().first, 0.08)
        assertFits(layout)
    }

    private func accepts(_ spacerFrame: CGRect, length: CGFloat = 100, anchorGap: CGFloat = 0) -> Bool {
        SpacerFitter.isAccepted(
            spacerFrame: spacerFrame, toggleFrame: toggleFrame, requestedLength: length, anchorGap: anchorGap
        )
    }

    private func assertFits(_ layout: FitHarness, file: StaticString = #filePath, line: UInt = #line) {
        let total = layout.overflow.length + layout.spacer.length
        XCTAssertLessThanOrEqual(total, layout.limit, file: file, line: line)
        XCTAssertLessThanOrEqual(layout.limit - total, 14, file: file, line: line)
    }

    private func assertCancellationStopsWrites(_ layout: FitHarness) throws {
        let pending = try XCTUnwrap(layout.pending.first)
        let overflowWrites = layout.overflow.writes
        let spacerWrites = layout.spacer.writes

        layout.fitter.cancel()
        XCTAssertTrue(pending.isCancelled)
        pending.perform()
        XCTAssertEqual(layout.overflow.writes, overflowWrites)
        XCTAssertEqual(layout.spacer.writes, spacerWrites)
        XCTAssertEqual(layout.pending.count, 1)
    }

    @MainActor
    private final class FitHarness {
        struct Item {
            var length: CGFloat
            private(set) var frame = CGRect.zero
            private(set) var writes: [CGFloat] = []
            private var lastFittingLength: CGFloat = 0
            private var overflowed = false

            init(length: CGFloat) {
                self.length = length
            }

            mutating func setLength(_ length: CGFloat) {
                guard self.length != length else { return }
                self.length = length
                writes.append(length)
            }

            mutating func settle(anchor: CGRect, limit: CGFloat) {
                lastFittingLength = min(lastFittingLength, limit)
                // After rejection, the origin freezes until a known fitting width has settled.
                overflowed = length > limit || (overflowed && length > lastFittingLength)
                if !overflowed {
                    lastFittingLength = length
                }
                frame = CGRect(x: anchor.minX - lastFittingLength, y: 0, width: length, height: 24)
            }
        }

        var toggleFrame = CGRect(x: 1674, y: 0, width: 24, height: 24)
        var screenFrame = CGRect(x: 0, y: 0, width: 2368, height: 900)
        var auxiliaryTopRightArea: CGRect?
        var limit: CGFloat
        var ready = true
        var misplaceOuterItem = false
        var failures = 0
        private(set) var overflow = Item(length: 0)
        private(set) var spacer = Item(length: 10)
        private(set) var delays: [Double] = []
        private(set) var pending: [DispatchWorkItem] = []

        lazy var fitter = SpacerFitter { [weak self] delay, work in
            guard let self else { return }
            XCTAssertTrue(self.pending.allSatisfy(\.isCancelled))
            self.delays.append(delay)
            self.pending.append(work)
        }

        var leftmostSpacerIsOccluded: Bool {
            let frame = spacer.length > 0 ? spacer.frame : overflow.frame
            return frame.minX <= toggleFrame.minX - limit
        }

        init(limit: CGFloat) {
            self.limit = limit
        }

        func fit() {
            fitter.fit(relay)
        }

        func refit() {
            fitter.refit(relay, overflowLength: overflow.length, spacerLength: spacer.length)
        }

        func validateRestoredLengths() {
            fitter.validateRestoredLengths(relay)
        }

        func transition(to collapsed: Bool, fitted: (overflow: CGFloat, spacer: CGFloat), divider: CGFloat) {
            StatusBarController.applySpacerLengths(relay, collapsed: collapsed, fitted: fitted, divider: divider)
        }

        func runNext() {
            guard !pending.isEmpty else { return XCTFail("Expected pending work") }
            let work = pending.removeFirst()
            if !work.isCancelled {
                let systemCap = floor(screenFrame.width * 0.5)
                overflow.settle(anchor: toggleFrame, limit: min(limit, systemCap))
                let remaining = max(0, limit - overflow.length)
                spacer.settle(anchor: overflow.frame, limit: min(remaining, systemCap))
            }
            work.perform()
        }

        func runPending() {
            for _ in 0..<40 where !pending.isEmpty {
                runNext()
            }
            XCTAssertTrue(pending.isEmpty)
        }

        private lazy var relay = SpacerFitter.Relay(
            overflow: SpacerFitter.Stage(
                readLayout: { [unowned self] in layout(spacer: overflow.frame, anchor: toggleFrame) },
                setLength: { [unowned self] in overflow.setLength($0) }
            ),
            spacer: SpacerFitter.Stage(
                readLayout: { [unowned self] in
                    let frame = misplaceOuterItem ? toggleFrame : spacer.frame
                    return layout(spacer: frame, anchor: overflow.frame)
                },
                setLength: { [unowned self] in spacer.setLength($0) }
            ),
            prepare: { [unowned self] in ready },
            onFailure: { [unowned self] in failures += 1 }
        )

        private func layout(spacer: CGRect, anchor: CGRect) -> SpacerFitter.Layout {
            SpacerFitter.Layout(
                spacerFrame: spacer, anchorFrame: anchor, screenFrame: screenFrame,
                auxiliaryTopRightArea: auxiliaryTopRightArea
            )
        }
    }
}

final class PanelPositionerTests: XCTestCase {
    private let size = CGSize(width: 276, height: 300)
    private let screen = CGRect(x: 0, y: 25, width: 1440, height: 850)

    func testCentersBelowAnchor() {
        let origin = PanelPositioner.calculateOrigin(
            anchorRect: CGRect(x: 1000, y: 872, width: 26, height: 24),
            panelSize: size, visibleFrame: screen
        )
        XCTAssertEqual(origin, CGPoint(x: 875, y: 566))
    }

    func testClampsRightAndTopToVisibleFrame() {
        let origin = PanelPositioner.calculateOrigin(
            anchorRect: CGRect(x: 1430, y: 955, width: 26, height: 24),
            panelSize: size, visibleFrame: screen
        )
        XCTAssertEqual(origin, CGPoint(x: 1156, y: 567))
    }

    func testClampsLeftAndBottomOnDisplayWithNegativeCoordinates() {
        let visible = CGRect(x: -1920, y: -850, width: 1920, height: 1080)
        let origin = PanelPositioner.calculateOrigin(
            anchorRect: CGRect(x: -1910, y: -800, width: 26, height: 24),
            panelSize: size, visibleFrame: visible
        )
        XCTAssertEqual(origin, CGPoint(x: -1912, y: -842))
    }

    func testHandlesOversizedPanelWithCustomPadding() {
        let origin = PanelPositioner.calculateOrigin(
            anchorRect: CGRect(x: 400, y: 880, width: 24, height: 20),
            panelSize: CGSize(width: 2000, height: 1200), visibleFrame: screen,
            verticalGap: 13, screenPadding: 12
        )
        XCTAssertEqual(origin, CGPoint(x: 12, y: 37))
    }

    func testCustomGapAdjustsUnclampedPosition() {
        let origin = PanelPositioner.calculateOrigin(
            anchorRect: CGRect(x: 400, y: 700, width: 24, height: 20),
            panelSize: size, visibleFrame: screen, verticalGap: 17
        )
        XCTAssertEqual(origin, CGPoint(x: 274, y: 383))
    }
}

@MainActor
final class SettingsPanelControllerTests: XCTestCase {
    private func makeSession(onClose: @escaping @MainActor () -> Void) throws -> SettingsPanelSession {
        let frame = try XCTUnwrap(NSScreen.main).visibleFrame
        let anchor = CGRect(x: frame.midX, y: frame.maxY - 24, width: 24, height: 24)
        return SettingsPanelSession(
            config: .init(anchorRect: anchor, updateAvailable: false, notice: nil, waitingForAccess: false),
            receive: { _ in XCTFail("Unexpected settings change") }, onClose: onClose
        )
    }

    func testSettingsChildDisplaysBuiltInPanel() async throws {
        let session = try makeSession(onClose: {})
        defer { session.closeAndRelease() }
        session.start { process in
            // Launch the actual settings executable without injecting the XCTest host.
            process.environment = ProcessInfo.processInfo.environment.filter {
                !$0.key.hasPrefix("XCTest") && !$0.key.hasPrefix("DYLD_")
            }
            try process.run()
        }
        for _ in 0..<150 where !session.isChildReady && session.localPanel == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(session.isChildReady)
        XCTAssertNil(session.localPanel)
    }

    func testLaunchErrorShowsLocalPanelAndClosesOnce() throws {
        var closed = 0
        let session = try makeSession { closed += 1 }
        session.start { _ in throw CocoaError(.executableNotLoadable) }
        XCTAssertTrue(session.localPanel?.isVisible == true)
        session.localPanel?.cancelOperation(nil)
        session.closeAndRelease()
        XCTAssertNil(session.localPanel)
        XCTAssertEqual(closed, 1)
    }

    func testExitBeforeReadyAndTimeoutBothRecover() async throws {
        for earlyExit in [true, false] {
            var closed = 0
            let session = try makeSession { closed += 1 }
            session.start(timeoutSeconds: earlyExit ? 10 : 0.1) { child in
                child.executableURL = URL(fileURLWithPath: earlyExit ? "/usr/bin/false" : "/bin/sleep")
                child.arguments = earlyExit ? [] : ["5"]
                try child.run()
            }
            for _ in 0..<100 where session.localPanel == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertTrue(session.localPanel?.isVisible == true)
            XCTAssertEqual(closed, 0)
            session.closeAndRelease()
            XCTAssertEqual(closed, 1)
        }
    }

    func testReadyThenEOFAndCancelledStartupDoNotReopen() async throws {
        for cancel in [false, true] {
            var closed = 0
            let session = try makeSession { closed += 1 }
            session.start(timeoutSeconds: 0.5) { child in
                child.executableURL = URL(fileURLWithPath: cancel ? "/bin/sleep" : "/bin/echo")
                child.arguments = cancel ? ["5"] : [String(decoding: try SettingsPanelSession.Message.ready.encodedLine().dropLast(), as: UTF8.self)]
                try child.run()
            }
            if cancel { session.closeAndRelease() }
            try await Task.sleep(for: .milliseconds(650))
            XCTAssertEqual(closed, 1)
            XCTAssertNil(session.localPanel)
            session.closeAndRelease()
        }
    }

    func testPanelStreamPreservesPartialAndConsecutiveCommandsBeforeEOF() async throws {
        let pipe = Pipe()
        let expected: [SettingsPanelSession.Message] = [
            .preferences(autoCollapse: false, seconds: 6, arrow: "double"),
            .requestAccess, .checkForUpdates, .quit
        ]
        let data = try expected.reduce(into: Data()) { $0.append(try $1.encodedLine()) }
        try pipe.fileHandleForWriting.write(contentsOf: data.prefix(4))
        try pipe.fileHandleForWriting.write(contentsOf: data.dropFirst(4))
        try pipe.fileHandleForWriting.close()
        var received: [SettingsPanelSession.Message] = []
        try await SettingsPanelSession.readMessages(from: pipe.fileHandleForReading) { received.append($0) }
        XCTAssertEqual(received, expected)
    }

    func testBuiltInSettingsPanelSizesAndReleasesContent() throws {
        let screen = try XCTUnwrap(NSScreen.main)
        let anchor = CGRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.maxY - 24, width: 24, height: 24)
        var closeCount = 0
        let panel = SettingsPanelController(
            anchorRect: anchor,
            settingsChanged: { _, _, _ in },
            readLaunchAtLogin: { false },
            setLaunchAtLogin: { _ in XCTFail("Showing settings must not write login items") },
            quit: { XCTFail("Showing settings must not quit the application") },
            onClose: { closeCount += 1 }
        )

        panel.show()
        XCTAssertEqual(panel.frame.width, 276)
        XCTAssertGreaterThan(panel.frame.height, 100)
        if #available(macOS 26.0, *) {
            XCTAssertTrue(panel.contentView is NSGlassEffectView)
        } else {
            XCTAssertTrue(panel.contentView is NSVisualEffectView)
        }

        panel.cancelOperation(nil)
        panel.closeAndRelease()
        XCTAssertNil(panel.contentView)
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(closeCount, 1)
    }
}

@MainActor
final class StatusBarIconFactoryTests: XCTestCase {
    func testIconsAreTemplatesAtTheSpecifiedSizes() {
        for style in [ArrowIconStyle.single, .double] {
            for isCollapsed in [true, false] {
                let image = StatusBarIconFactory.arrowImage(style: style, isCollapsed: isCollapsed)
                XCTAssertTrue(image.isTemplate)
                XCTAssertEqual(image.size, CGSize(width: 18, height: 18))
            }
        }

        let divider = StatusBarIconFactory.expandedDividerImage()
        XCTAssertTrue(divider.isTemplate)
        XCTAssertEqual(divider.size, CGSize(width: 10, height: 18))
    }

    func testArrowStateReversesDirectionAndDoubleArrowHasMoreInk() throws {
        let left = try alphaRows(StatusBarIconFactory.arrowImage(style: .single, isCollapsed: true))
        let right = try alphaRows(StatusBarIconFactory.arrowImage(style: .single, isCollapsed: false))
        let double = try alphaRows(StatusBarIconFactory.arrowImage(style: .double, isCollapsed: true))

        let center = left.count / 2
        let leftTip = try XCTUnwrap(left[center].firstIndex { $0 > 0.5 })
        let rightTip = try XCTUnwrap(right[center].firstIndex { $0 > 0.5 })
        XCTAssertLessThan(leftTip, rightTip)
        XCTAssertGreaterThan(double.joined().reduce(0, +), left.joined().reduce(0, +) * 1.5)
    }

    func testArrowRemainsVisibleAndCenteredDuringFlip() throws {
        for style in [ArrowIconStyle.single, .double] {
            let image = StatusBarIconFactory.arrowImage(style: style, collapseProgress: 0.5)
            XCTAssertTrue(image.isTemplate)
            let rows = try alphaRows(image)
            let center = rows[rows.count / 2]
            XCTAssertTrue(center.contains { $0 > 0.5 })
            XCTAssertEqual(center, Array(center.reversed()))
        }
    }

    func testDividerDrawsAThinTranslucentLine() throws {
        let rows = try alphaRows(StatusBarIconFactory.expandedDividerImage())
        let center = rows[rows.count / 2]
        let ink = center.filter { $0 > 0.1 }
        XCTAssertEqual(ink.count, 1)
        XCTAssertLessThan(try XCTUnwrap(ink.first), 0.5)
    }

    private func alphaRows(_ image: NSImage) throws -> [[CGFloat]] {
        var rect = CGRect(origin: .zero, size: image.size)
        let context = try XCTUnwrap(CGContext(
            data: nil, width: Int(image.size.width), height: Int(image.size.height),
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        let drawn = try XCTUnwrap(image.cgImage(forProposedRect: &rect, context: graphics, hints: nil))
        context.draw(drawn, in: rect)
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        return (0..<bitmap.pixelsHigh).map { y in
            (0..<bitmap.pixelsWide).map { x in bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0 }
        }
    }
}

@MainActor
final class SystemIconManagerTests: XCTestCase {
    func testManagedIconsUseControlCenterKeys() {
        XCTAssertEqual(ManagedSystemIcon.allCases.map(\.rawValue), [
            "WiFi", "Bluetooth", "Battery", "Sound", "FocusModes", "ScreenMirroring", "Siri"
        ])
    }

    func testHideAndRestorePreserveOriginalIntegerValues() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let backend = MockSystemPreferenceBackend(["WiFi": 2, "Battery": 9, "Sound": 18])
            let manager = SystemIconManager(settings: settings, backend: backend)

            try manager.setAllHidden(true, icons: [.wifi, .battery, .sound])
            XCTAssertEqual(backend.writes, [["WiFi": 8, "Battery": 8, "Sound": 8]])
            XCTAssertEqual(backend.reloads, 1)
            XCTAssertEqual(settings.savedSystemIconStates, ["WiFi": 2, "Battery": 9, "Sound": 18])
            XCTAssertEqual(manager.hiddenIcons(), [.wifi, .battery, .sound])

            try manager.setAllHidden(false, icons: [.wifi, .battery, .sound])
            XCTAssertEqual(backend.values, ["WiFi": 2, "Battery": 9, "Sound": 18])
            XCTAssertEqual(backend.reloads, 2)
            XCTAssertTrue(manager.hiddenIcons().isEmpty)
        }
    }

    func testRepeatedHideKeepsOriginalAndDoesNotReload() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let backend = MockSystemPreferenceBackend(["Bluetooth": 2])
            let manager = SystemIconManager(settings: settings, backend: backend)

            try manager.setHidden(true, for: .bluetooth)
            try manager.setHidden(true, for: .bluetooth)
            XCTAssertEqual(backend.reloads, 1)
            XCTAssertEqual(settings.savedSystemIconStates, ["Bluetooth": 2])
            try manager.setHidden(false, for: .bluetooth)
            XCTAssertEqual(backend.values["Bluetooth"], 2)
        }
    }

    func testMissingAndPreviouslyHiddenIconsUseVisibleFallback() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let backend = MockSystemPreferenceBackend(["Siri": 8, "Sound": 18])
            let manager = SystemIconManager(settings: settings, backend: backend)
            try manager.setHidden(true, for: .focusModes)
            try manager.setAllHidden(false, icons: [.focusModes, .siri, .sound])
            XCTAssertEqual(backend.values, ["FocusModes": 18, "Siri": 18, "Sound": 18])
            XCTAssertEqual(backend.reloads, 2)
        }
    }

    func testEmptyDuplicateAndVisibleRequestsDoNotWriteUnnecessarily() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let backend = MockSystemPreferenceBackend(["ScreenMirroring": 2])
            let manager = SystemIconManager(settings: settings, backend: backend)
            try manager.setAllHidden(true, icons: [])
            try manager.setHidden(false, for: .screenMirroring)
            XCTAssertTrue(backend.writes.isEmpty)
            XCTAssertEqual(backend.reloads, 0)
            try manager.setAllHidden(true, icons: [.screenMirroring, .screenMirroring])
            XCTAssertEqual(backend.writes, [["ScreenMirroring": 8]])
            XCTAssertEqual(backend.reloads, 1)
        }
    }

    func testFailedWritePreservesRestoreValueAndSkipsReload() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let backend = MockSystemPreferenceBackend(["WiFi": 2])
            let manager = SystemIconManager(settings: settings, backend: backend)
            backend.shouldFail = true

            XCTAssertThrowsError(try manager.setHidden(true, for: .wifi))
            XCTAssertEqual(settings.savedSystemIconStates["WiFi"], 2)
            XCTAssertEqual(backend.values["WiFi"], 2)
            XCTAssertEqual(backend.reloads, 0)

            backend.shouldFail = false
            try manager.setHidden(true, for: .wifi)
            try manager.setHidden(false, for: .wifi)
            XCTAssertEqual(backend.values["WiFi"], 2)
            XCTAssertEqual(backend.reloads, 2)
        }
    }
}

@MainActor
private final class MockSystemPreferenceBackend: SystemPreferenceBackend {
    private(set) var values: [String: Int]
    private(set) var writes: [[String: Int]] = []
    private(set) var reloads = 0
    var shouldFail = false

    init(_ values: [String: Int]) {
        self.values = values
    }

    func readValues(for keys: [String]) -> [String: Int] {
        values.filter { keys.contains($0.key) }
    }

    func writeValues(_ values: [String: Int]) throws {
        if shouldFail { throw CocoaError(.fileWriteUnknown) }
        writes.append(values)
        self.values.merge(values) { _, new in new }
    }

    func reloadControlCenter() {
        reloads += 1
    }
}

@MainActor
private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
    let suiteName = "com.foldbar.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    try body(defaults)
}
