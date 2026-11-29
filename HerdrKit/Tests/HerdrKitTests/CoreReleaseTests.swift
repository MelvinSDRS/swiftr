import Foundation
import Testing
@testable import HerdrKit

/// herdr-core updates: what latest.json says, releases in order, and what
/// `hc update` reports.
@Suite struct CoreReleaseTests {
    @Test func versionsCompareByPart() throws {
        let v = { (text: String) throws -> CoreVersion in try #require(CoreVersion(text)) }
        #expect(try v("0.1.21") > v("0.1.20"))
        #expect(try v("0.1.100") > v("0.1.21"))
        #expect(try v("1.0.0") > v("0.99.99"))
        #expect(try v("0.2") == v("0.2.0"))
        #expect(try v("hc 0.1.20") == v("0.1.20"))
        #expect(try v("hc 0.1.20").description == "0.1.20")
    }

    @Test func notAVersion() {
        #expect(CoreVersion("") == nil)
        #expect(CoreVersion("0..1") == nil)
        #expect(CoreVersion("latest") == nil)
    }

    @Test func latestJSONReads() throws {
        let json = try JSON(text: #"{"version":"0.1.21","generation":1,"notes":"**Bold.** More.","targets":{}}"#)
        #expect(CoreRelease(json: json) == CoreRelease(version: "0.1.21", generation: 1, notes: "**Bold.** More."))
        #expect(CoreRelease(json: try JSON(text: #"{"version":"0.2.0"}"#)) == CoreRelease(version: "0.2.0"))
        #expect(CoreRelease(json: try JSON(text: #"{"notes":"x"}"#)) == nil)
        #expect(CoreRelease(json: try JSON(text: #"{"version":"soon"}"#)) == nil)
    }

    @Test func releasesComeFromTheEnvironmentsServer() {
        #expect(CoreRelease.latestURL(environment: [:]).absoluteString == "https://releases.herdr.dev/core/latest.json")
        #expect(CoreRelease.latestURL(environment: ["HERDR_RELEASES_URL": ""]).absoluteString == "https://releases.herdr.dev/core/latest.json")
        #expect(CoreRelease.latestURL(environment: ["HERDR_RELEASES_URL": "http://127.0.0.1:8123/"]).absoluteString == "http://127.0.0.1:8123/core/latest.json")
    }

    @Test func aStalledNetworkGetsASecondTry() async throws {
        let environment = ["HERDR_RELEASES_URL": "http://stall.test"]
        ReleaseServer.answers = [.failure(URLError(.timedOut)), .success(#"{"version":"0.1.21"}"#)]
        #expect(try await CoreRelease.latest(environment: environment, session: ReleaseServer.session) == CoreRelease(version: "0.1.21"))
        #expect(ReleaseServer.answers.isEmpty)

        // Two stalls in a row: the look fails, as it did before.
        ReleaseServer.answers = [.failure(URLError(.timedOut)), .failure(URLError(.networkConnectionLost)), .success(#"{"version":"0.1.21"}"#)]
        await #expect(throws: URLError.self) { try await CoreRelease.latest(environment: environment, session: ReleaseServer.session) }
        #expect(ReleaseServer.answers.count == 1)

        // No network at all: no second try.
        ReleaseServer.answers = [.failure(URLError(.notConnectedToInternet)), .success(#"{"version":"0.1.21"}"#)]
        await #expect(throws: URLError.self) { try await CoreRelease.latest(environment: environment, session: ReleaseServer.session) }
        #expect(ReleaseServer.answers.count == 1)

        // An answer that names no release: no second try either.
        ReleaseServer.answers = [.success("{}"), .success(#"{"version":"0.1.21"}"#)]
        await #expect(throws: CoreError.self) { try await CoreRelease.latest(environment: environment, session: ReleaseServer.session) }
        #expect(ReleaseServer.answers.count == 1)
    }

    @Test func whatUpdatesReport() {
        // What hc 0.1.20 printed for its update to 0.1.21.
        let real = CoreUpdateOutcome(output: #"{"now":"hc 0.1.21","path":"/h/.local/share/herdr-core/active/Herdr Core.app/Contents/MacOS/herdr-core","pid":74032,"release":"0.1.21","restarted":true,"was":"hc 0.1.20"}"#, status: 0)
        #expect(real.updated && real.restarted && real.release == "0.1.21" && real.error == nil)

        let done = CoreUpdateOutcome(output: #"{"now":"hc 0.1.21","release":"0.1.21","updated":true}"#, status: 0)
        #expect(done.updated && !done.restarted && done.release == "0.1.21" && done.error == nil)

        let same = CoreUpdateOutcome(output: "Downloading…\n" + #"{"now":"hc 0.1.20","release":"0.1.20","updated":false}"# + "\n", status: 0)
        #expect(!same.updated && same.release == "0.1.20" && same.error == nil)

        let restarted = CoreUpdateOutcome(output: #"{"now":"hc 0.1.21","restarted":true,"updated":false}"#, status: 0)
        #expect(restarted.restarted && restarted.release == "0.1.21")

        let refused = CoreUpdateOutcome(output: #"{"error":{"hint":"","kind":"refused","message":"/x is not a working hc"}}"#, status: 1)
        #expect(refused.error == CoreError(kind: "refused", message: "/x is not a working hc"))

        let hinted = CoreUpdateOutcome(output: #"{"error":{"hint":"brew upgrade herdr-core","kind":"managed","message":"Homebrew installed hc."}}"#, status: 1)
        #expect(hinted.error?.hint == "brew upgrade herdr-core")

        let crashed = CoreUpdateOutcome(output: "something broke\n\n", status: 2)
        #expect(crashed.error?.message == "something broke")
        #expect(CoreUpdateOutcome(output: "", status: 2).error?.message == "hc stopped with status 2.")
    }
}

/// A release server that gives its answers in order, one per request.
private final class ReleaseServer: URLProtocol {
    nonisolated(unsafe) static var answers: [Result<String, URLError>] = []

    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReleaseServer.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard !Self.answers.isEmpty, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        switch Self.answers.removeFirst() {
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .success(let text):
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(text.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}
