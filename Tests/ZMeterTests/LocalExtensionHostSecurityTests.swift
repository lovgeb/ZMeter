import Foundation
import XCTest
@testable import ZMeterCore

private final class InMemoryExtensionKeyStore: APIKeyStoring {
    private var storage: [String: String] = [:]

    func readKey(account: String) -> String? {
        storage[account]
    }

    @discardableResult
    func saveKey(_ value: String, account: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        storage[account] = trimmed
        return true
    }

    @discardableResult
    func deleteKey(account: String) -> Bool {
        storage.removeValue(forKey: account)
        return true
    }
}

final class LocalExtensionHostSecurityTests: XCTestCase {
    func testExtensionSecretAccountPreventsDelimiterCollisionsAndSupportsLegacyFallback() {
        let firstAccount = KeychainStore.extensionSecretAccount(extensionID: "acme.billing", secretID: "token")
        let secondAccount = KeychainStore.extensionSecretAccount(extensionID: "acme", secretID: "billing.token")
        XCTAssertNotEqual(firstAccount, secondAccount)
        XCTAssertEqual(firstAccount, "ext:acme.billing:token")
        XCTAssertEqual(secondAccount, "ext:acme:billing.token")

        XCTAssertEqual(
            KeychainStore.legacyExtensionSecretAccount(extensionID: "custom-demo", secretID: "api_key"),
            "ext.custom-demo.api_key"
        )
        XCTAssertNil(KeychainStore.legacyExtensionSecretAccount(extensionID: "acme.billing", secretID: "token"))
        XCTAssertNil(KeychainStore.legacyExtensionSecretAccount(extensionID: "acme", secretID: "billing.token"))

        let keychain = InMemoryExtensionKeyStore()
        XCTAssertTrue(keychain.saveKey("legacy-secret", account: "ext.custom-demo.api_key"))
        let descriptor = ExtensionSecretDescriptor(id: "api_key", label: "API Key")
        let resolved = LocalExtensionHost.resolveSecret(
            descriptor,
            extensionID: "custom-demo",
            keychain: keychain,
            environment: [:]
        )
        XCTAssertEqual(resolved.value, "legacy-secret")
        XCTAssertEqual(resolved.source, .keychain)

        XCTAssertTrue(keychain.saveKey("ambiguous-secret", account: "ext.acme.billing.token"))
        let dottedDescriptor = ExtensionSecretDescriptor(id: "billing.token", label: "Token")
        let dottedResolved = LocalExtensionHost.resolveSecret(
            dottedDescriptor,
            extensionID: "acme",
            keychain: keychain,
            environment: [:]
        )
        XCTAssertNil(dottedResolved.value)
        XCTAssertEqual(dottedResolved.source, .none)
    }

    func testManifestValidationRejectsDirectoryMismatchAndDottedIdentifiers() throws {
        let rootDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let extDir = rootDir.appending(component: "demo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        try writeScript(at: extDir.appending(component: "probe.sh"), executable: true)

        let host = LocalExtensionHost(extensionsDirectoryURL: rootDir)

        let mismatchManifest = ExtensionManifest(id: "other", name: "Other", command: ["./probe.sh"])
        XCTAssertThrowsError(try host.validateManifest(mismatchManifest, in: extDir)) { error in
            XCTAssertEqual(
                error as? ExtensionValidationError,
                .directoryNameMismatch(expected: "demo", actual: "other")
            )
        }

        let dottedIDManifest = ExtensionManifest(id: "acme.billing", name: "Dotted", command: ["./probe.sh"])
        XCTAssertThrowsError(try host.validateManifest(dottedIDManifest, in: extDir)) { error in
            XCTAssertEqual(error as? ExtensionValidationError, .invalidIdentifier("acme.billing"))
        }

        let dottedSecretManifest = ExtensionManifest(
            id: "demo",
            name: "Demo",
            command: ["./probe.sh"],
            secrets: [ExtensionSecretDescriptor(id: "billing.token", label: "Token")]
        )
        XCTAssertThrowsError(try host.validateManifest(dottedSecretManifest, in: extDir)) { error in
            XCTAssertEqual(error as? ExtensionValidationError, .invalidSecretDescriptor("billing.token"))
        }
    }

    func testDiscoverAndValidateRejectSymlinkedExtensionDirectoryAndManifest() throws {
        let sandbox = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let rootDir = sandbox.appending(component: "extensions", directoryHint: .isDirectory)
        let externalDir = sandbox.appending(component: "external-ext", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        try writeScript(at: externalDir.appending(component: "probe.sh"), executable: true)

        let extManifestJSON = """
        {"schemaVersion": 1, "id": "external-ext", "name": "External", "command": ["./probe.sh"]}
        """
        let externalManifestURL = externalDir.appending(component: "manifest.json")
        try extManifestJSON.write(to: externalManifestURL, atomically: true, encoding: .utf8)

        let symlinkedExtDir = rootDir.appending(component: "external-ext", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: symlinkedExtDir, withDestinationURL: externalDir)

        let linkedManifestDir = rootDir.appending(component: "linked-manifest", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: linkedManifestDir, withIntermediateDirectories: true)
        try writeScript(at: linkedManifestDir.appending(component: "probe.sh"), executable: true)
        try FileManager.default.createSymbolicLink(
            at: linkedManifestDir.appending(component: "manifest.json"),
            withDestinationURL: externalManifestURL
        )

        let host = LocalExtensionHost(extensionsDirectoryURL: rootDir)
        let discovered = host.discoverExtensions()
        XCTAssertFalse(discovered.contains { $0.id == "external-ext" })

        let linkedEntry = try XCTUnwrap(discovered.first { $0.id == "linked-manifest" })
        XCTAssertFalse(linkedEntry.isValid)
        XCTAssertFalse(linkedEntry.isEnabled)
        XCTAssertNotNil(linkedEntry.validationError)

        let directManifest = ExtensionManifest(id: "external-ext", name: "External", command: ["./probe.sh"])
        XCTAssertThrowsError(try host.validateManifest(directManifest, in: symlinkedExtDir)) { error in
            XCTAssertEqual(error as? ExtensionValidationError, .executableEscapesDirectory)
        }
        XCTAssertThrowsError(try host.validateManifest(directManifest, in: externalDir)) { error in
            XCTAssertEqual(error as? ExtensionValidationError, .executableEscapesDirectory)
        }
    }

    func testDuplicateExtensionIdentifiersAreAllRejected() throws {
        let rootDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let firstManifest = ExtensionManifest(id: "custom-demo", name: "First", command: ["./probe.sh"])
        let secondManifest = ExtensionManifest(id: "CUSTOM-DEMO", name: "Second", command: ["./probe.sh"])
        let otherManifest = ExtensionManifest(id: "other-ext", name: "Other", command: ["./probe.sh"])

        let items = [
            DiscoveredExtension(
                id: "custom-demo",
                directoryURL: rootDir.appending(component: "custom-demo", directoryHint: .isDirectory),
                manifest: firstManifest,
                executablePath: "/tmp/a",
                arguments: [],
                validationError: nil,
                isEnabled: true
            ),
            DiscoveredExtension(
                id: "CUSTOM-DEMO",
                directoryURL: rootDir.appending(component: "CUSTOM-DEMO", directoryHint: .isDirectory),
                manifest: secondManifest,
                executablePath: "/tmp/b",
                arguments: [],
                validationError: nil,
                isEnabled: true
            ),
            DiscoveredExtension(
                id: "other-ext",
                directoryURL: rootDir.appending(component: "other-ext", directoryHint: .isDirectory),
                manifest: otherManifest,
                executablePath: "/tmp/c",
                arguments: [],
                validationError: nil,
                isEnabled: true
            )
        ]

        let deduped = LocalExtensionHost.deduplicateDiscoveredExtensions(items)
        XCTAssertFalse(deduped[0].isValid)
        XCTAssertFalse(deduped[0].isEnabled)
        XCTAssertTrue(deduped[0].validationError?.contains("Duplicate extension identifier") == true)
        XCTAssertFalse(deduped[1].isValid)
        XCTAssertFalse(deduped[1].isEnabled)
        XCTAssertTrue(deduped[1].validationError?.contains("Duplicate extension identifier") == true)
        XCTAssertTrue(deduped[2].isValid)
        XCTAssertTrue(deduped[2].isEnabled)
    }

    func testNewlyDiscoveredExtensionsDefaultToDisabledAndExecuteRefusesDisabled() throws {
        let rootDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let extDir = rootDir.appending(component: "custom-demo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        try writeScript(at: extDir.appending(component: "probe.sh"), executable: true)
        let manifestJSON = """
        {"schemaVersion": 1, "id": "custom-demo", "name": "Custom Demo", "command": ["./probe.sh"]}
        """
        try manifestJSON.write(to: extDir.appending(component: "manifest.json"), atomically: true, encoding: .utf8)

        let suiteName = "ZMeterTests.OptIn.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var commandInvoked = false
        let service = TokscaleService(
            keychain: InMemoryExtensionKeyStore(),
            localConfigURL: rootDir.appending(component: "missing.json"),
            extensionsDirectoryURL: rootDir,
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            commandRunner: { _, _, _, _ in
                commandInvoked = true
                return Data("{}".utf8)
            }
        )

        let discovered = service.discoverExtensions()
        XCTAssertEqual(discovered.count, 1)
        XCTAssertFalse(discovered[0].isEnabled)
        XCTAssertFalse(service.isExtensionEnabled("custom-demo"))

        let outcome = service.executeExtension(discovered[0])
        guard case .failure = outcome else {
            return XCTFail("Expected disabled extension execution to fail")
        }
        XCTAssertFalse(commandInvoked)
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-ext-sec-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeScript(at url: URL, executable: Bool) throws {
        try "#!/bin/sh\necho '{}'\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: executable ? 0o755 : 0o644],
            ofItemAtPath: url.path(percentEncoded: false)
        )
    }
}
