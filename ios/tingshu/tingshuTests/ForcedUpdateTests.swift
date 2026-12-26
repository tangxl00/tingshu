import XCTest
import UIKit
@testable import tingshu

final class ForcedUpdateTests: XCTestCase {
    private let ipa = "TingYou-unsigned-2.7.5-138.ipa"
    private var download: String { "https://github.com/tangxl00/tingshu/releases/download/v2.7.5/\(ipa)" }

    @MainActor
    func testUpdateIconsLoadFromApplicationAssets() async {
        let options = AppIconStore.options
        XCTAssertEqual(options.first?.thumbName, "IconThumbClassic")
        for option in options {
            XCTAssertNotNil(UIImage(named: option.thumbName), option.thumbName)
        }
    }

    private func release(minimum: String = "2.7.5", enforced: String = "2026-12-29T03:09:51.000Z") -> [String: Any] {
        [
            "tag_name": "v2.7.5", "draft": false, "prerelease": false,
            "html_url": "https://github.com/tangxl00/tingshu/releases/tag/v2.7.5",
            "published_at": "2026-12-26T03:09:51Z",
            "server_time": "2026-12-29T03:09:51.000Z",
            "assets": [["name": ipa, "browser_download_url": download, "state": "uploaded", "size": 5000]],
            "update_policy": ["ios": ["minimum_version": minimum, "enforce_at": enforced]]
        ]
    }

    private func decision(_ json: [String: Any], current: String = "2.7.4",
                          from: String = AppUpdate.apiURLs[0],
                          responseURL: String? = nil, status: Int = 200,
                          cache: String = "MISS", age: String? = nil,
                          date: String = "Tue, 29 Dec 2026 03:09:51 GMT",
                          includeGrace: Bool = false) -> ForcedUpdate? {
        var headers = ["Date": date, "X-Cache": cache]
        headers["X-Cache-Age"] = age
        let response = HTTPURLResponse(url: URL(string: responseURL ?? from)!, statusCode: status,
                                      httpVersion: "HTTP/1.1", headerFields: headers)!
        let candidate = ForcedUpdate.evaluate(json, response: response, source: from, current: current)
        return includeGrace ? candidate : candidate?.required
    }

    private func legacyRelease() -> [String: Any] {
        ["published_at": "2026-12-26T03:09:51Z", "tag_name": "v2.7.5",
         "html_url": "https://github.com/tangxl00/tingshu/releases/tag/v2.7.5",
         "assets": [["name": ipa, "browser_download_url": download, "size": 5000]]]
    }

    func testLegacyServiceUsesHTTPDateButNeverOverridesExplicitPolicy() {
        let legacy = legacyRelease()
        XCTAssertEqual(decision(legacy)?.version, "2.7.5")
        XCTAssertNil(decision(legacy, current: "2.7.5"))
        XCTAssertNil(decision(legacy, date: "Tue, 29 Dec 2026 03:09:50 GMT"))
        XCTAssertNil(decision(legacy, date: "2026-12-29T03:09:51Z"))
        XCTAssertNil(decision(legacy, date: ""))
        for key in ["draft", "prerelease", "server_time", "update_policy"] {
            var incomplete = legacy
            incomplete[key] = NSNull()
            XCTAssertNil(decision(incomplete))
        }
        var withdrawn = legacy
        withdrawn["update_policy"] = [String: Any]()
        XCTAssertNil(decision(withdrawn))
        var wrongTag = legacy
        wrongTag["html_url"] = "https://github.com/tangxl00/tingshu/releases/tag/v2.7.3"
        XCTAssertNil(decision(wrongTag))
        var wrongAsset = legacy
        wrongAsset["assets"] = [["name": ipa, "browser_download_url": download, "size": 0]]
        XCTAssertNil(decision(wrongAsset))
        wrongAsset["assets"] = [["name": ipa, "browser_download_url": download,
                                 "state": "starter", "size": 12345]]
        XCTAssertNil(decision(wrongAsset))
    }

    func testOnlyAuthoritativeFreshResponsesCanLock() {
        for json in [legacyRelease(), release()] {
            var altered = json
            altered["html_url"] = "https://example.org/releases/tag/v2.7.5"
            XCTAssertNil(decision(altered))
            XCTAssertNotNil(decision(json, cache: "HIT", age: "0"))
            XCTAssertNotNil(decision(json, cache: "HIT", age: "600"))
            XCTAssertNil(decision(json, cache: "HIT"))
            for age in ["601", "-1", "1.0", "expired"] {
                XCTAssertNil(decision(json, cache: "HIT", age: age))
            }
            for cache in ["STALE", "unknown", ""] { XCTAssertNil(decision(json, cache: cache)) }
            XCTAssertNil(decision(json, responseURL: AppUpdate.apiURLs[1]))
            XCTAssertNil(decision(json, status: 206))
            XCTAssertNil(decision(json, status: 502))
        }
        var notUploaded = release()
        notUploaded["assets"] = [["name": ipa, "browser_download_url": download,
                                  "state": "starter", "size": 5000]]
        XCTAssertNil(decision(notUploaded))
        notUploaded["assets"] = legacyRelease()["assets"]
        XCTAssertNil(decision(notUploaded))
    }

    func testThreeFullDaysByServerClockAndVersionFloor() throws {
        let payload = try JSONSerialization.data(withJSONObject: release())
        let roundTrip = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        let allowed = try XCTUnwrap(decision(roundTrip))
        XCTAssertEqual(allowed.version, "2.7.5")
        XCTAssertEqual(allowed.minimum, "2.7.5")
        XCTAssertEqual(allowed.directURL.absoluteString, download)
        XCTAssertEqual(allowed.primaryURL.absoluteString, DownloadMirrors.primary(for: download))
        XCTAssertNil(decision(release(), current: "2.7.5"))
        XCTAssertNil(decision(release(), current: "2.7.10"))
        XCTAssertNil(decision(release(minimum: "2.7.4")))
        XCTAssertNil(decision(release(minimum: "2.7.6")))
        XCTAssertNil(decision(release(enforced: "2026-12-29T03:09:50.999Z")))
        XCTAssertNil(decision(release(enforced: "2026-12-29T03:09:51.001Z")))
        var early = release()
        early["server_time"] = "2026-12-29T03:09:50.999Z"
        XCTAssertNil(decision(early))
    }

    func testUntrustedOrIncompleteResponsesCannotLockTheApplication() {
        for source in Array(AppUpdate.apiURLs.dropFirst()) + [AppUpdate.apiURLs[0] + "?x=1"] {
            XCTAssertNil(decision(release(), from: source))
        }
        for key in ["draft", "prerelease", "published_at", "server_time", "assets", "update_policy"] {
            var json = release()
            json.removeValue(forKey: key)
            XCTAssertNil(decision(json), key)
        }
        for key in ["draft", "prerelease"] {
            var json = release()
            json[key] = true
            XCTAssertNil(decision(json))
        }
        var androidOnly = release()
        androidOnly["update_policy"] = ["android": ["minimum_version": "2.7.5", "enforce_at": "2026-12-29T03:09:51Z"]]
        XCTAssertNil(decision(androidOnly))
        for invalid in ["2.7", "2.7.5.1", "2..7.5", "02.7.5", "2.7.5 ", "2.7.5-beta", "v2.7.5", "2.7.+5"] {
            XCTAssertNil(decision(release(minimum: invalid)), invalid)
            XCTAssertNil(decision(release(), current: invalid), invalid)
        }
        for invalid in ["2026-12-29", "2026-12-29T03:09:51", "2026-02-31T03:09:51Z", "bad-date"] {
            var json = release()
            json["published_at"] = invalid
            XCTAssertNil(decision(json), invalid)
        }
    }

    func testOnlyMatchingOfficialIPAAccepted() {
        var json = release()
        for bad in [download + "?extra=1", "https://example.org/\(ipa)", download.replacingOccurrences(of: "v2.7.5", with: "v2.7.4")] {
            json["assets"] = [["name": ipa, "browser_download_url": bad, "state": "uploaded", "size": 5024]]
            XCTAssertNil(decision(json))
        }
        json["assets"] = [["name": ipa, "browser_download_url": download, "state": "uploaded", "size": 0]]
        XCTAssertNil(decision(json))
        for name in ["TingYou-unsigned-2.7.4-137.ipa", "TingYou-unsigned-2.7.5-138-preview.ipa", "tingyou-android-release.apk"] {
            json["assets"] = [["name": name, "browser_download_url": download.replacingOccurrences(of: ipa, with: name), "state": "uploaded", "size": 5024]]
            XCTAssertNil(decision(json))
        }
    }

    @MainActor
    func testDeadlineRequiresFreshConfirmation() async throws {
        let early = "Tue, 29 Dec 2026 03:09:50 GMT"
        let policy = try XCTUnwrap(decision(legacyRelease(), date: early, includeGrace: true))
        XCTAssertEqual(policy.remaining, 1)
        XCTAssertNil(policy.required)
        var fresh = release()
        fresh["server_time"] = "2026-12-29T03:09:50.000Z"
        XCTAssertEqual(decision(fresh, includeGrace: true)?.remaining, 1)
        let info = UpdateInfo(latestVersion: policy.version, changelog: "", htmlUrl: "", apkUrl: nil,
                              ipaUrl: download, iosVersion: policy.version, publishedAt: nil)
        var callCount = 0
        let rechecked = expectation(description: "到期联网复查")
        let gate = UpdateGate { sendStatistics in
            XCTAssertFalse(sendStatistics)
            callCount += 1
            if callCount == 1 { return (info, policy) }
            rechecked.fulfill()
            throw URLError(.timedOut)
        }
        await gate.refresh()
        XCTAssertNil(gate.required)
        await fulfillment(of: [rechecked], timeout: 6)
        XCTAssertEqual(callCount, 2)
        XCTAssertNil(gate.required)
    }

    @MainActor
    func testOfflineCancelsInFlightResultEvenIfLoaderReturnsSuccess() async throws {
        let rule = try XCTUnwrap(decision(release()))
        let info = UpdateInfo(latestVersion: rule.version, changelog: "", htmlUrl: "", apkUrl: nil,
                              ipaUrl: download, iosVersion: rule.version, publishedAt: nil)
        var continuation: CheckedContinuation<UpdateGate.Result, Never>?
        let gate = UpdateGate { _ in
            await withCheckedContinuation { continuation = $0 }
        }
        let refresh = Task { await gate.refresh() }
        while continuation == nil { await Task.yield() }
        XCTAssertTrue(gate.checking)
        gate.networkChanged(false)
        continuation?.resume(returning: (info, rule))
        await refresh.value
        XCTAssertNil(gate.required)
        XCTAssertFalse(gate.checking)
    }

    @MainActor
    func testRetryFailureRevocationAndNetworkLossUnlockImmediately() async throws {
        let rule = try XCTUnwrap(decision(release()))
        let info = UpdateInfo(latestVersion: rule.version, changelog: "", htmlUrl: "", apkUrl: nil,
                              ipaUrl: download, iosVersion: rule.version, publishedAt: nil)
        var callCount = 0
        let gate = UpdateGate { _ in
            callCount += 1
            if callCount == 2 { throw URLError(.timedOut) }
            return (info, callCount == 4 ? nil : rule)
        }
        await gate.refresh()
        XCTAssertEqual(gate.required, rule)
        await gate.refresh()
        XCTAssertNil(gate.required)
        await gate.refresh()
        XCTAssertEqual(gate.required, rule)
        await gate.refresh()
        XCTAssertNil(gate.required)
        await gate.refresh()
        XCTAssertEqual(gate.required, rule)
        gate.networkChanged(false)
        XCTAssertNil(gate.required)
        await gate.refresh()
        XCTAssertEqual(callCount, 5)
        XCTAssertFalse(gate.checking)
    }
}
