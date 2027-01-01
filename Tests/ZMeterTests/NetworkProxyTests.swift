import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#else
    import CFNetwork
#endif

final class NetworkProxyTests: XCTestCase {
    var isolatedSuites: [String] = []

    override func tearDown() {
        NetworkProxyConfiguration.setActiveProxyURL(nil)
        for suite in isolatedSuites {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        isolatedSuites.removeAll()
        super.tearDown()
    }

    @MainActor
    func makeIsolatedStore() -> Store {
        let suiteName = "com.zmeter.tests.proxy.\(UUID().uuidString)"
        isolatedSuites.append(suiteName)
        let defaults = UserDefaults(suiteName: suiteName) ?? UserDefaults()
        return Store(defaults: defaults)
    }

    func testParseAcceptsSupportedSchemesAndNormalizesWhitespaceAndCase() throws {
        XCTAssertEqual(try NetworkProxyConfiguration.parse(nil).get(), nil)
        XCTAssertEqual(try NetworkProxyConfiguration.parse("").get(), nil)
        XCTAssertEqual(try NetworkProxyConfiguration.parse("   \n\t  ").get(), nil)

        let http = try XCTUnwrap(NetworkProxyConfiguration.parse("  HTTP://127.0.0.1:7890/  ").get())
        XCTAssertEqual(http, NetworkProxyEndpoint(scheme: .http, host: "127.0.0.1", port: 7890))
        XCTAssertEqual(http.normalizedURLString, "http://127.0.0.1:7890")

        let https = try XCTUnwrap(NetworkProxyConfiguration.parse("https://Proxy.Example.COM:8443").get())
        XCTAssertEqual(https, NetworkProxyEndpoint(scheme: .https, host: "proxy.example.com", port: 8443))
        XCTAssertEqual(https.normalizedURLString, "https://proxy.example.com:8443")

        let socks5 = try XCTUnwrap(NetworkProxyConfiguration.parse("SOCKS5://127.0.0.1:1080").get())
        XCTAssertEqual(socks5, NetworkProxyEndpoint(scheme: .socks5, host: "127.0.0.1", port: 1080))
        XCTAssertEqual(socks5.normalizedURLString, "socks5://127.0.0.1:1080")

        let ipv6 = try XCTUnwrap(NetworkProxyConfiguration.parse("socks5://[::1]:1080").get())
        XCTAssertEqual(ipv6.host, "::1")
        XCTAssertEqual(ipv6.port, 1080)
        XCTAssertEqual(ipv6.normalizedURLString, "socks5://[::1]:1080")
    }

    func testParseRejectsUnsupportedSchemesCredentialsMissingHostInvalidPortsAndPaths() {
        XCTAssertEqual(NetworkProxyConfiguration.parse("ftp://127.0.0.1:21"), .failure(.unsupportedScheme))
        XCTAssertEqual(NetworkProxyConfiguration.parse("socks4://127.0.0.1:1080"), .failure(.unsupportedScheme))
        XCTAssertEqual(NetworkProxyConfiguration.parse("127.0.0.1:7890"), .failure(.unsupportedScheme))

        XCTAssertEqual(
            NetworkProxyConfiguration.parse("http://user:pass@127.0.0.1:7890"),
            .failure(.credentialsNotAllowed)
        )
        XCTAssertEqual(
            NetworkProxyConfiguration.parse("https://user@proxy.example.com:8443"),
            .failure(.credentialsNotAllowed)
        )
        XCTAssertEqual(
            NetworkProxyConfiguration.parse("socks5://:pass@127.0.0.1:1080"),
            .failure(.credentialsNotAllowed)
        )
        XCTAssertEqual(
            NetworkProxyConfiguration.parse("http://@127.0.0.1:7890"),
            .failure(.credentialsNotAllowed)
        )

        XCTAssertEqual(NetworkProxyConfiguration.parse("http://:7890"), .failure(.missingHost))
        XCTAssertEqual(NetworkProxyConfiguration.parse("http://"), .failure(.missingHost))

        XCTAssertEqual(NetworkProxyConfiguration.parse("http://127.0.0.1"), .failure(.missingOrInvalidPort))
        XCTAssertEqual(NetworkProxyConfiguration.parse("http://127.0.0.1:0"), .failure(.missingOrInvalidPort))
        XCTAssertEqual(NetworkProxyConfiguration.parse("http://127.0.0.1:65536"), .failure(.missingOrInvalidPort))
        XCTAssertEqual(NetworkProxyConfiguration.parse("http://127.0.0.1:abc"), .failure(.missingOrInvalidPort))

        XCTAssertEqual(NetworkProxyConfiguration.parse("http://127.0.0.1:7890/proxy"), .failure(.invalidFormat))
        XCTAssertEqual(NetworkProxyConfiguration.parse("http://127.0.0.1:7890?a=1"), .failure(.invalidFormat))
        XCTAssertEqual(NetworkProxyConfiguration.parse("http://127.0.0.1:7890#frag"), .failure(.invalidFormat))
        XCTAssertEqual(NetworkProxyConfiguration.parse("http://127.0.0.1: 7890"), .failure(.invalidFormat))
    }

    func testLocalBypassListCoversLoopbackLinkLocalAndLocalDomain() {
        XCTAssertEqual(
            NetworkProxyConfiguration.localBypassList,
            ["localhost", "127.0.0.0/8", "::1", "169.254.0.0/16", "fe80::/10", "*.local"]
        )
    }

    #if !canImport(FoundationNetworking)
        func testConnectionProxyDictionaryGeneratesHTTPHTTPSAndSOCKS5WithLocalBypass() throws {
            XCTAssertNil(NetworkProxyConfiguration.connectionProxyDictionary(for: nil))

            let httpEndpoint = NetworkProxyEndpoint(scheme: .http, host: "127.0.0.1", port: 7890)
            let httpDict = try XCTUnwrap(NetworkProxyConfiguration.connectionProxyDictionary(for: httpEndpoint))
            XCTAssertEqual(httpDict[kCFNetworkProxiesHTTPEnable as String] as? Int, 1)
            XCTAssertEqual(httpDict[kCFNetworkProxiesHTTPProxy as String] as? String, "127.0.0.1")
            XCTAssertEqual(httpDict[kCFNetworkProxiesHTTPPort as String] as? Int, 7890)
            XCTAssertEqual(httpDict[kCFNetworkProxiesHTTPSEnable as String] as? Int, 1)
            XCTAssertEqual(httpDict[kCFNetworkProxiesHTTPSProxy as String] as? String, "127.0.0.1")
            XCTAssertEqual(httpDict[kCFNetworkProxiesHTTPSPort as String] as? Int, 7890)
            XCTAssertNil(httpDict[kCFNetworkProxiesSOCKSEnable as String])
            XCTAssertEqual(
                httpDict[kCFNetworkProxiesExceptionsList as String] as? [String],
                NetworkProxyConfiguration.localBypassList
            )
            XCTAssertEqual(httpDict[kCFNetworkProxiesExcludeSimpleHostnames as String] as? Int, 1)

            let httpsEndpoint = NetworkProxyEndpoint(scheme: .https, host: "proxy.example.com", port: 8443)
            let httpsDict = try XCTUnwrap(NetworkProxyConfiguration.connectionProxyDictionary(for: httpsEndpoint))
            XCTAssertEqual(httpsDict[kCFNetworkProxiesHTTPEnable as String] as? Int, 1)
            XCTAssertEqual(httpsDict[kCFNetworkProxiesHTTPProxy as String] as? String, "proxy.example.com")
            XCTAssertEqual(httpsDict[kCFNetworkProxiesHTTPPort as String] as? Int, 8443)
            XCTAssertEqual(httpsDict[kCFNetworkProxiesHTTPSEnable as String] as? Int, 1)
            XCTAssertEqual(httpsDict[kCFNetworkProxiesHTTPSProxy as String] as? String, "proxy.example.com")
            XCTAssertEqual(httpsDict[kCFNetworkProxiesHTTPSPort as String] as? Int, 8443)
            XCTAssertEqual(
                httpsDict[kCFNetworkProxiesExceptionsList as String] as? [String],
                NetworkProxyConfiguration.localBypassList
            )

            let socksEndpoint = NetworkProxyEndpoint(scheme: .socks5, host: "127.0.0.1", port: 1080)
            let socksDict = try XCTUnwrap(NetworkProxyConfiguration.connectionProxyDictionary(for: socksEndpoint))
            XCTAssertEqual(socksDict[kCFNetworkProxiesSOCKSEnable as String] as? Int, 1)
            XCTAssertEqual(socksDict[kCFNetworkProxiesSOCKSProxy as String] as? String, "127.0.0.1")
            XCTAssertEqual(socksDict[kCFNetworkProxiesSOCKSPort as String] as? Int, 1080)
            XCTAssertNil(socksDict[kCFNetworkProxiesHTTPEnable as String])
            XCTAssertNil(socksDict[kCFNetworkProxiesHTTPSEnable as String])
            XCTAssertEqual(
                socksDict[kCFNetworkProxiesExceptionsList as String] as? [String],
                NetworkProxyConfiguration.localBypassList
            )
            XCTAssertEqual(socksDict[kCFNetworkProxiesExcludeSimpleHostnames as String] as? Int, 1)
        }
    #endif

    func testRemoteTransportsRotateSessionsDynamicallyWhenProxyChanges() {
        NetworkProxyConfiguration.setActiveProxyURL(nil)

        let statusTransport = URLSessionProviderStatusTransport()
        let fxTransport = URLSessionExchangeRateTransport()

        let initialDirect = DirectAPIHTTPTransport.sharedSession
        let initialStatus = statusTransport.activeSession
        let initialFX = fxTransport.session

        XCTAssertTrue(DirectAPIHTTPTransport.sharedSession === initialDirect)
        XCTAssertTrue(statusTransport.activeSession === initialStatus)
        XCTAssertTrue(fxTransport.session === initialFX)

        NetworkProxyConfiguration.setActiveProxyURL("socks5://127.0.0.1:1080")

        let proxiedDirect = DirectAPIHTTPTransport.sharedSession
        let proxiedStatus = statusTransport.activeSession
        let proxiedFX = fxTransport.session

        XCTAssertFalse(proxiedDirect === initialDirect)
        XCTAssertFalse(proxiedStatus === initialStatus)
        XCTAssertFalse(proxiedFX === initialFX)

        for session in [proxiedDirect, proxiedStatus, proxiedFX] {
            let config = session.configuration
            XCTAssertNil(config.httpCookieStorage)
            XCTAssertFalse(config.httpShouldSetCookies)
            XCTAssertNil(config.urlCache)
            XCTAssertNil(config.urlCredentialStorage)
            #if !canImport(FoundationNetworking)
                XCTAssertEqual(config.connectionProxyDictionary?[kCFNetworkProxiesSOCKSEnable as String] as? Int, 1)
                XCTAssertEqual(
                    config.connectionProxyDictionary?[kCFNetworkProxiesSOCKSProxy as String] as? String,
                    "127.0.0.1"
                )
                XCTAssertEqual(config.connectionProxyDictionary?[kCFNetworkProxiesSOCKSPort as String] as? Int, 1080)
                XCTAssertEqual(
                    config.connectionProxyDictionary?[kCFNetworkProxiesExceptionsList as String] as? [String],
                    NetworkProxyConfiguration.localBypassList
                )
            #endif
        }

        NetworkProxyConfiguration.setActiveProxyURL(nil)

        let clearedDirect = DirectAPIHTTPTransport.sharedSession
        let clearedStatus = statusTransport.activeSession
        let clearedFX = fxTransport.session

        XCTAssertFalse(clearedDirect === proxiedDirect)
        XCTAssertFalse(clearedStatus === proxiedStatus)
        XCTAssertFalse(clearedFX === proxiedFX)
        #if !canImport(FoundationNetworking)
            XCTAssertNil(clearedDirect.configuration.connectionProxyDictionary)
            XCTAssertNil(clearedStatus.configuration.connectionProxyDictionary)
            XCTAssertNil(clearedFX.configuration.connectionProxyDictionary)
        #endif
    }
}
