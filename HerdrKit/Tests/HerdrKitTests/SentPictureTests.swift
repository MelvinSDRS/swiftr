import CryptoKit
import Foundation
import Testing
@testable import HerdrKit

/// Copies of the pictures agents send: made while the file still holds what
/// was sent, shown from then on, gone after 30 days.
@MainActor @Suite(.serialized) final class SentPictureTests {
    private let fm = FileManager.default
    private let root = URL.temporaryDirectory.appending(path: "herdr-sent-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var copies: URL { root.appending(path: "copies", directoryHint: .isDirectory) }
    private var shot: URL { root.appending(path: "fin.png") }

    init() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        SentPictures.folder = copies
    }

    deinit {
        SentPictures.folder = nil
        try? FileManager.default.removeItem(at: root)
    }

    /// The line of `data` sent from `path`, compact as Claude Code writes it.
    private func sent(_ data: Data, from path: String, id: String = "send", at date: Date = Date()) -> Data {
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return try! JSONSerialization.data(withJSONObject: [
            "type": "user", "uuid": id, "timestamp": date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true)),
            "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": "1 file delivered to user."]]],
            "toolUseResult": ["display": "render", "attachments": [
                ["path": path, "size": data.count, "isImage": true, "pathValidated": true, "content_sha256": sha],
            ]],
        ] as [String: Any], options: .withoutEscapingSlashes)
    }

    private func picture(_ line: Data) throws -> URL {
        let read = try #require(Transcript.read(line))
        return try #require(read.results.first?.1.pictures.first).url
    }

    private func entries() -> [String] { (try? fm.contentsOfDirectory(atPath: copies.path)) ?? [] }

    @Test func eachMessageKeepsItsOwnPictureWhenTheFileIsWrittenAgain() throws {
        // Same size, so only what they hold tells them apart.
        let first = Data("first picture".utf8), second = Data("other picture".utf8)
        try first.write(to: shot)
        let one = sent(first, from: shot.path, id: "one")
        let shownOne = try picture(one)
        try second.write(to: shot)
        let two = sent(second, from: shot.path, id: "two")
        let shownTwo = try picture(two)
        #expect(try Data(contentsOf: shownOne) == first)
        #expect(try Data(contentsOf: shownTwo) == second)
        #expect(shownOne.lastPathComponent == "fin.png" && shownTwo.lastPathComponent == "fin.png")
        // Read again later, the file gone: still the copies.
        try fm.removeItem(at: shot)
        #expect(try picture(one) == shownOne)
        #expect(try picture(two) == shownTwo)
        #expect(entries().count == 2)
    }

    @Test func aFileWrittenAgainBeforeItsCopyIsNotTakenForTheOneSent() throws {
        let line = sent(Data("first picture".utf8), from: shot.path)
        try Data("other picture".utf8).write(to: shot)
        #expect(try picture(line).path == shot.path)
        #expect(entries().isEmpty)
        // Nor one of another size, nor one that is gone.
        try Data("longer than the first picture".utf8).write(to: shot)
        #expect(try picture(line).path == shot.path)
        try fm.removeItem(at: shot)
        #expect(try picture(line).path == shot.path)
        #expect(entries().isEmpty)
    }

    @Test func aLinkIsCopiedAsThePictureItNames() throws {
        let data = Data("first picture".utf8)
        try data.write(to: shot)
        let link = root.appending(path: "latest.png")
        try fm.createSymbolicLink(at: link, withDestinationURL: shot)
        let copy = try picture(sent(data, from: link.path))
        try fm.removeItem(at: shot)
        #expect(try Data(contentsOf: copy) == data)
        #expect(copy.lastPathComponent == "latest.png")
    }

    @Test func copiesGoThirtyDaysAfterThePictureWasSent() throws {
        let day: TimeInterval = 86400
        let now = Date()
        let old = Data("old".utf8), again = Data("sent again".utf8)
        let oldShot = root.appending(path: "old.png"), againShot = root.appending(path: "again.png")
        try old.write(to: oldShot)
        try again.write(to: againShot)
        let oldLine = sent(old, from: oldShot.path, at: now - 29 * day)
        let oldCopy = try picture(oldLine)
        let firstAgain = sent(again, from: againShot.path, id: "a", at: now - 29 * day)
        let againCopy = try picture(firstAgain)
        // Sent once more since, then the first message read again: the last send counts.
        _ = try picture(sent(again, from: againShot.path, id: "b", at: now - 2 * day))
        _ = try picture(firstAgain)

        SentPictures.removeOld(now: now)
        #expect(fm.fileExists(atPath: oldCopy.path))
        SentPictures.removeOld(now: now + 2 * day)
        #expect(!fm.fileExists(atPath: oldCopy.path))
        #expect(fm.fileExists(atPath: againCopy.path))
        // A picture sent longer ago isn't copied again.
        let ancient = sent(old, from: oldShot.path, at: now - 31 * day)
        #expect(try picture(ancient).path == oldShot.path)
    }

    @Test func namesFromATranscriptStayInTheFolder() throws {
        let data = Data("first picture".utf8)
        try data.write(to: shot)
        for sha in ["../../escape", String(repeating: "/", count: 64), ""] {
            #expect(SentPictures.picture(path: shot.path, sha256: sha, size: nil, sent: Date()).url.path == shot.path)
        }
        #expect(entries().isEmpty)
    }

    @Test func aConversationOutOfSightIsFollowed() async throws {
        let transcript = root.appending(path: "chat.jsonl")
        let first = Data("first picture".utf8), second = Data("other picture".utf8)
        try first.write(to: shot)
        try (sent(first, from: shot.path, id: "one") + Data("\n".utf8)).write(to: transcript)
        let watch = SentPictureWatch()
        watch.follow([transcript.path])
        defer { watch.follow([]) }
        try await until { entries().count == 1 }

        // The agent writes the file again and sends it, then once more without sending.
        try second.write(to: shot)
        let two = sent(second, from: shot.path, id: "two")
        let handle = try FileHandle(forWritingTo: transcript)
        try handle.seekToEnd()
        try handle.write(contentsOf: two + Data("\n".utf8))
        try handle.close()
        try await until { entries().filter { !$0.hasPrefix(".") }.count == 2 }
        try Data("third picture".utf8).write(to: shot)
        #expect(try Data(contentsOf: picture(two)) == second)
    }

    private func until(_ done: () -> Bool) async throws {
        for _ in 0 ..< 200 where !done() { try await Task.sleep(for: .milliseconds(25)) }
        #expect(done())
    }
}
