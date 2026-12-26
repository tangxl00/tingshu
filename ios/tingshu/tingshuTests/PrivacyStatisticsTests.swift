import XCTest
@testable import tingshu

final class PrivacyStatisticsTests: XCTestCase {
    private final class Vault: StatisticsKeychainStorage {
        var entries = [String: String]()
        var reads = [String]()
        var unavailable = false
        func read(_ account: String) throws -> String? {
            reads.append(account)
            if unavailable { throw CocoaError(.fileReadUnknown) }
            return entries[account]
        }
        func write(_ value: String, for account: String) throws {
            if unavailable { throw CocoaError(.fileWriteUnknown) }
            entries[account] = value
        }
    }

    func testDefaultUpgradeReinstallAndExistingPreference() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let vault = Vault()
        func make() -> DeviceIdStore { DeviceIdStore(defaults: defaults, keychain: vault) }
        let original = UUID().uuidString.lowercased()
        defaults.set(original, forKey: "tingshu.anonymous.device.id")
        let first = make()
        XCTAssertTrue(first.isEnabled)
        XCTAssertEqual(first.current, original)
        XCTAssertNil(defaults.string(forKey: "tingshu.anonymous.device.id"))
        defaults.removePersistentDomain(forName: name)
        let next = make()
        XCTAssertEqual(next.current, original)
        try next.setEnabled(false)
        XCTAssertNil(next.current)
        defaults.removePersistentDomain(forName: name)
        vault.reads = []
        let last = make()
        XCTAssertFalse(last.isEnabled)
        XCTAssertNil(last.current)
        XCTAssertFalse(vault.reads.contains("identifier"))
        try last.resetIdentifier()
        XCTAssertNil(last.current)
        try last.setEnabled(true)
        let fresh = try XCTUnwrap(last.current)
        XCTAssertNotEqual(fresh, original)
        XCTAssertEqual(make().current, fresh)
    }

    func testOriginalHostOnlyAndKeychainRecovery() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let vault = Vault()
        let identity = DeviceIdStore(defaults: defaults, keychain: vault)
        let url = try XCTUnwrap(URL(string: AppUpdate.apiURLs[0]))
        func header(_ target: URL) -> String? {
            AppUpdate.updateRequest(for: target, identity: identity).value(forHTTPHeaderField: "X-Private-Device-Id")
        }
        vault.unavailable = true
        XCTAssertNil(header(url))
        XCTAssertTrue(vault.entries.isEmpty)
        vault.unavailable = false
        XCTAssertTrue(identity.isEnabled)
        XCTAssertNotNil(header(url))
        XCTAssertEqual(header(url), vault.entries["identifier"])
        let request = AppUpdate.updateRequest(for: url, identity: identity)
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Device-Id"))
        XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
        let retry = AppUpdate.updateRequest(for: url, identity: identity, sendStatistics: false)
        XCTAssertNil(retry.value(forHTTPHeaderField: "X-Private-Device-Id"))
        for api in AppUpdate.apiURLs.dropFirst() {
            XCTAssertNil(header(try XCTUnwrap(URL(string: api))))
        }
        XCTAssertNil(header(url.appendingPathComponent("extra")))
        XCTAssertNil(header(try XCTUnwrap(URL(string: "https://example.org/?target=\(url.absoluteString)"))))
        vault.unavailable = true
        XCTAssertThrowsError(try identity.setEnabled(false))
        XCTAssertNil(header(url))
        vault.unavailable = false
        let recovered = DeviceIdStore(defaults: defaults, keychain: vault)
        XCTAssertFalse(recovered.isEnabled)
        XCTAssertEqual(vault.entries["participation"], "off")
    }
}
