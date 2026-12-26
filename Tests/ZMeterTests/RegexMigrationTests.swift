import Foundation
import XCTest
@testable import ZMeterCore

final class RegexMigrationTests: XCTestCase {
    func testEnvKeyRegexRedactsProviderAndSecretZMeterKeysWhilePreservingNonSecretFlags() {
        let input = [
            "GLM_API_KEY=glm-val-1",
            "ZAI_API_KEY=\"zai-val-2\"",
            "anthropic_api_key: 'ant-val-3'",
            "OPENAI_API_KEY = open-val-4",
            "GOOGLE_API_KEY=goog-val-5",
            "GEMINI_API_KEY=gem-val-6",
            "GITHUB_TOKEN=gh-val-7",
            "COPILOT_API_KEY=cop-val-8",
            "MOONSHOT_API_KEY=moon-val-9",
            "KIMI_API_KEY=kimi-val-10",
            "MINIMAX_API_KEY=mini-val-11",
            "OPENCODE_API_KEY=oc-val-12",
            "CURSOR_API_KEY=cur-val-13",
            "ZMETER_CUSTOM_SECRET=zmeter-sec-14",
            "ZMETER_DEBUG_TOKEN=zmeter-sec-15"
        ].joined(separator: " ")

        let redacted = ZMeterLogger.redact(input, homePath: "")

        XCTAssertEqual(
            redacted,
            [
                "GLM_API_KEY=[REDACTED]",
                "ZAI_API_KEY=\"[REDACTED]\"",
                "anthropic_api_key: '[REDACTED]'",
                "OPENAI_API_KEY = [REDACTED]",
                "GOOGLE_API_KEY=[REDACTED]",
                "GEMINI_API_KEY=[REDACTED]",
                "GITHUB_TOKEN=[REDACTED]",
                "COPILOT_API_KEY=[REDACTED]",
                "MOONSHOT_API_KEY=[REDACTED]",
                "KIMI_API_KEY=[REDACTED]",
                "MINIMAX_API_KEY=[REDACTED]",
                "OPENCODE_API_KEY=[REDACTED]",
                "CURSOR_API_KEY=[REDACTED]",
                "ZMETER_CUSTOM_SECRET=[REDACTED]",
                "ZMETER_DEBUG_TOKEN=[REDACTED]"
            ].joined(separator: " ")
        )

        let nonSecret = [
            "ZMETER_DEBUG=1",
            "ZMETER_WINDOW=main",
            "ZMETER_LANG=zh",
            "ZMETER_SETTINGS=open",
            "ZMETER_SETUP=1",
            "ZMETER_UNCLIPPED=1",
            "ZMETER_AGENT=claude",
            "ZMETER_SUBS=1",
            "ZMETER_EXPORT_TEST=1"
        ].joined(separator: " ")
        XCTAssertEqual(ZMeterLogger.redact(nonSecret, homePath: ""), nonSecret)
    }

    func testBearerHeaderAndTokenRegexRedaction() {
        XCTAssertEqual(
            ZMeterLogger.redact("Authorization: Bearer my-oauth-token-abcdef", homePath: ""),
            "Authorization: Bearer [REDACTED]"
        )
        XCTAssertEqual(
            ZMeterLogger.redact("authorization :   bearer   tok+en/123==", homePath: ""),
            "authorization :   bearer   [REDACTED]"
        )
        XCTAssertEqual(
            ZMeterLogger.redact("header Bearer abcDEF0123-._~+/== done", homePath: ""),
            "header Bearer [REDACTED] done"
        )
        XCTAssertEqual(
            ZMeterLogger.redact("bearer shortToken", homePath: ""),
            "bearer [REDACTED]"
        )
    }

    func testSecretFieldRegexRedactsJSONAndKeyValueVariants() {
        let json = """
        {"api_key":"v1","api-key":"v2","access_token":"v3","refresh_token":"v4",\
        "oauth_token":"v5","id_token":"v6","client_secret":"v7","auth_token":"v8",\
        "token":"v9","secret":"v10"}
        """
        let expectedJSON = """
        {"api_key":"[REDACTED]","api-key":"[REDACTED]","access_token":"[REDACTED]",\
        "refresh_token":"[REDACTED]","oauth_token":"[REDACTED]","id_token":"[REDACTED]",\
        "client_secret":"[REDACTED]","auth_token":"[REDACTED]",\
        "token":"[REDACTED]","secret":"[REDACTED]"}
        """
        XCTAssertEqual(ZMeterLogger.redact(json, homePath: ""), expectedJSON)

        let keyValue = "api_key=plain123; secret: plain456, token=plain789}"
        XCTAssertEqual(
            ZMeterLogger.redact(keyValue, homePath: ""),
            "api_key=[REDACTED]; secret: [REDACTED], token=[REDACTED]}"
        )
    }

    func testTokenPrefixRegexRedactsKnownFormatsAndIgnoresShortTokens() {
        let jwt = "eyJ0123456789.eyJ0123456789.sig0123456789"
        let input = [
            "sk-1234567890ab",
            "ghp_1234567890ab",
            "gho_1234567890ab",
            "ghu_1234567890ab",
            "ghs_1234567890ab",
            "ghr_1234567890ab",
            "AIza1234567890abcdef",
            "ya29.1234567890abcdef",
            jwt,
            "sk-short"
        ].joined(separator: " ")

        let expected = [
            "[REDACTED]",
            "[REDACTED]",
            "[REDACTED]",
            "[REDACTED]",
            "[REDACTED]",
            "[REDACTED]",
            "[REDACTED]",
            "[REDACTED]",
            "[REDACTED]",
            "sk-short"
        ].joined(separator: " ")

        XCTAssertEqual(ZMeterLogger.redact(input, homePath: ""), expected)
    }

    func testMacAndLinuxUserPathRedactionAndNonASCII() {
        let input = [
            "mac=/Users/alice/app",
            "other=/Users/bob/.config",
            "linux=/home/dave/proj",
            "unicode=/Users/jose\u{0301}/docs"
        ].joined(separator: " ")
        let redacted = ZMeterLogger.redact(input, homePath: "/Users/alice")
        XCTAssertEqual(
            redacted,
            "mac=~/app other=/Users/<redacted>/.config linux=/home/<redacted>/proj unicode=/Users/<redacted>/docs"
        )

        let linuxQuoted = "opened '/home/eve/file.txt' and \"/home/用户/app\""
        XCTAssertEqual(
            ZMeterLogger.redact(linuxQuoted, homePath: ""),
            "opened '/home/<redacted>/file.txt' and \"/home/<redacted>/app\""
        )
    }

    func testModelNameCanonicalExtractsHermesDefaultJSONVariants() {
        XCTAssertEqual(
            ModelName.canonical(#"{"default":"z-ai/glm-5.3-flash"}"#),
            "glm-5.3-flash"
        )
        XCTAssertEqual(
            ModelName.canonical(#"{ "default" : "z-ai/glm-5.3-flash-high" }"#),
            "glm-5.3-flash"
        )
        XCTAssertEqual(
            ModelName.canonical(#"{"provider":"hermes", "default" : "moonshotai/kimi-k3.1-pro", "extra": true}"#),
            "kimi-k3.1-pro"
        )
        XCTAssertEqual(
            ModelName.canonical(#"{"other":"value"}"#),
            #"{"other":"value"}"#
        )
        XCTAssertEqual(
            ModelName.canonical(#"{"default":""}"#),
            #"{"default":""}"#
        )
        XCTAssertEqual(
            ModelName.canonical("{\"default\":\"z-ai/glm-5.3\u{0301}\"}"),
            "glm-5.3\u{0301}"
        )
    }
}
