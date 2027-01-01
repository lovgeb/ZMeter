import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class OAuthRecoveryAndSignOutGuardTests: XCTestCase {
    func testSignOutConfirmationGuardRequiresConfirmAndResetsOnStateChanges() {
        var guardState = BrowserOAuthSignOutGuardState()
        XCTAssertFalse(guardState.isConfirmingSignOut)
        XCTAssertFalse(guardState.confirm())

        guardState.requestSignOut(isSignedIn: false, isAwaitingCallback: false, isBusy: false)
        XCTAssertFalse(guardState.isConfirmingSignOut)

        guardState.requestSignOut(isSignedIn: true, isAwaitingCallback: true, isBusy: false)
        XCTAssertFalse(guardState.isConfirmingSignOut)

        guardState.requestSignOut(isSignedIn: true, isAwaitingCallback: false, isBusy: true)
        XCTAssertFalse(guardState.isConfirmingSignOut)

        guardState.requestSignOut(isSignedIn: true, isAwaitingCallback: false, isBusy: false)
        XCTAssertTrue(guardState.isConfirmingSignOut)

        guardState.cancel()
        XCTAssertFalse(guardState.isConfirmingSignOut)
        XCTAssertFalse(guardState.confirm())

        guardState.requestSignOut(isSignedIn: true, isAwaitingCallback: false, isBusy: false)
        XCTAssertTrue(guardState.confirm())
        XCTAssertFalse(guardState.isConfirmingSignOut)
        XCTAssertFalse(guardState.confirm())

        guardState.requestSignOut(isSignedIn: true, isAwaitingCallback: false, isBusy: false)
        guardState.sync(isSignedIn: false, isAwaitingCallback: false, isBusy: false)
        XCTAssertFalse(guardState.isConfirmingSignOut)

        guardState.requestSignOut(isSignedIn: true, isAwaitingCallback: false, isBusy: false)
        guardState.sync(isSignedIn: true, isAwaitingCallback: true, isBusy: false)
        XCTAssertFalse(guardState.isConfirmingSignOut)

        guardState.requestSignOut(isSignedIn: true, isAwaitingCallback: false, isBusy: false)
        guardState.sync(isSignedIn: true, isAwaitingCallback: false, isBusy: true)
        XCTAssertFalse(guardState.isConfirmingSignOut)
    }

    @MainActor
    func testActiveOAuthAuthorizeURLLifecycleOnLaunchFailureReopenCancelAndError() throws {
        let suiteName = "ZMeterTests.OAuthRecoveryLifecycle.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = TokscaleService(
            keychain: InMemoryWebSessionKeychain(),
            localConfigURL: URL(filePath: "/tmp/nonexistent-zmeter-config.json"),
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil }
        )
        let store = Store(service: service, defaults: defaults)
        let config = try XCTUnwrap(BrowserOAuthProviderConfig.config(for: "claude"))

        var openedURLs: [URL] = []
        var shouldOpenSucceed = false
        store.browserURLOpener = { url in
            openedURLs.append(url)
            return shouldOpenSucceed
        }

        store.activeOAuthProviderKey = "claude"
        store.handleOAuthListenerReady(port: 43210, config: config, state: "oauth-state-abc")

        let authorizeURL = try XCTUnwrap(store.activeOAuthAuthorizeURL)
        XCTAssertTrue(store.activeOAuthBrowserLaunchFailed)
        XCTAssertEqual(openedURLs, [authorizeURL])
        XCTAssertTrue(authorizeURL.absoluteString.contains("state=oauth-state-abc"))
        XCTAssertTrue(authorizeURL.absoluteString.contains("code_challenge="))

        shouldOpenSucceed = true
        XCTAssertTrue(store.reopenActiveOAuthAuthorizeURL(forProvider: "claude"))
        XCTAssertFalse(store.activeOAuthBrowserLaunchFailed)
        XCTAssertEqual(openedURLs, [authorizeURL, authorizeURL])

        store.cancelBrowserOAuthSignIn(forProvider: "claude")
        XCTAssertNil(store.activeOAuthAuthorizeURL)
        XCTAssertFalse(store.activeOAuthBrowserLaunchFailed)
        XCTAssertNil(store.activeOAuthProviderKey)

        shouldOpenSucceed = false
        store.activeOAuthProviderKey = "claude"
        store.handleOAuthListenerReady(port: 43211, config: config, state: "oauth-state-def")
        XCTAssertNotNil(store.activeOAuthAuthorizeURL)
        XCTAssertTrue(store.activeOAuthBrowserLaunchFailed)

        store.handleOAuthListenerError("Loopback listener error", forProvider: "claude")
        XCTAssertNil(store.activeOAuthAuthorizeURL)
        XCTAssertFalse(store.activeOAuthBrowserLaunchFailed)
        XCTAssertNil(store.activeOAuthProviderKey)
    }

    @MainActor
    func testExpiredProviderRecoveryExtractionForDashboardBanner() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let expired: (QuotaSource) -> SourceHealth = { source in
            SourceHealth(
                source: source,
                status: .failed,
                timestamp: now,
                errorCategory: .authExpired,
                exitCode: 1,
                message: "Session expired"
            )
        }

        let sources: [SourceHealth] = [
            expired(.omp),
            expired(.agy),
            expired(.tokscale),
            expired(.localExtension(id: "custom-ext")),
            expired(.directAPI(provider: "claude")),
            expired(.webSession(provider: "claude")),
            expired(.webSession(provider: "cursor")),
            expired(.directAPI(provider: "z.ai"))
        ]

        XCTAssertEqual(
            DashboardView.quotaAuthExpiredCommands(sources: sources),
            ["omp login", "agy login", "tokscale login"]
        )

        let recoveries = DashboardView.quotaAuthExpiredProviderRecoveries(sources: sources, chinese: false)
        XCTAssertEqual(recoveries.map(\.providerKey), ["claude", "cursor", "z.ai"])

        XCTAssertEqual(recoveries[0].providerDisplayName, "Claude")
        XCTAssertEqual(recoveries[0].sourceDisplayName, "Claude Web Session")
        XCTAssertTrue(recoveries[0].supportsBrowserOAuth)

        XCTAssertEqual(recoveries[1].providerDisplayName, "Cursor")
        XCTAssertEqual(recoveries[1].sourceDisplayName, "Cursor Web Session")
        XCTAssertFalse(recoveries[1].supportsBrowserOAuth)

        XCTAssertEqual(recoveries[2].providerKey, "z.ai")
        XCTAssertFalse(recoveries[2].supportsBrowserOAuth)

        let zhRecoveries = DashboardView.quotaAuthExpiredProviderRecoveries(sources: sources, chinese: true)
        XCTAssertEqual(zhRecoveries[0].sourceDisplayName, "Claude 网页会话")
    }

    func testOAuthRecoveryAndSignOutLocalizationKeys() {
        let expected: [String: String] = [
            "Sign out of %@?": "退出登录 %@？",
            "Finish signing in using your browser.": "请在浏览器中完成登录。",
            "Having trouble? Paste sign-in link": "遇到问题？粘贴登录链接",
            "Could not open browser automatically.": "无法自动打开浏览器。",
            "Open Again": "重新打开",
            "Copy Sign-In Link": "复制登录链接",
            "Paste the final browser address": "粘贴浏览器最终地址",
            "Open %@ Settings": "打开 %@ 设置"
        ]

        for (key, chineseValue) in expected {
            XCTAssertEqual(L(key, chinese: false), key)
            XCTAssertEqual(L(key, chinese: true), chineseValue)
            XCTAssertFalse(key.contains("127.0.0.1"))
            XCTAssertFalse(key.contains("code#state"))
        }
    }
}
