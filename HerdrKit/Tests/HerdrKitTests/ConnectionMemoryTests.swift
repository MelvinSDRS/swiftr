import Darwin
import Foundation
import Testing
@testable import HerdrKit

/// The reader thread never ends, so its autorelease pool never drains on its
/// own: every reply it decodes must let go of its Foundation objects at once.
/// Before the fix, Swiftr held ~350 MB of decoded replies after 19 hours.
@Suite struct ConnectionMemoryTests {
    @Test func decodedRepliesAreFreed() async throws {
        let path = NSTemporaryDirectory() + "hk-mem-\(getpid()).sock"
        unlink(path)
        let listener = try FakeCore.listen(path)
        defer {
            Darwin.close(listener)
            unlink(path)
        }
        let count = 300
        let text = String(repeating: "é", count: 100_000)
        let junk = Data(#"{"jsonrpc":"2.0","id":0,"result":{"text":"\#(text)"}}"#.utf8)
        let server = Thread { FakeCore.serve(listener, junk: junk, count: count) }
        server.start()

        let endpoint = CoreEndpoint(session: "test", socketPath: path, hcPath: "/nonexistent", environment: [:])
        let c = try await CoreConnection.connect(to: endpoint)
        defer { c.close() }
        _ = try await c.call("warm")
        let before = mallocInUse()
        _ = try await c.call("flood")
        let grown = mallocInUse() - before
        // Kept, the replies would hold count × 200 KB (60 MB).
        #expect(grown < count * text.utf16.count * 2 / 4, "malloc grew \(grown / 1_000_000) MB")
    }

    private func mallocInUse() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
}

/// A core on a Unix socket: answers hello, then each call with replies no
/// call waits for (id 0: one, or `count` for "flood"), then its own answer.
private enum FakeCore {
    static func listen(_ path: String) throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard fd >= 0, bound == 0, Darwin.listen(fd, 1) == 0 else {
            Darwin.close(fd)
            throw CoreError.posix("listen \(path)")
        }
        return fd
    }

    static func serve(_ listener: Int32, junk: Data, count: Int) {
        let fd = Darwin.accept(listener, nil, nil)
        guard fd >= 0 else { return }
        defer { Darwin.close(fd) }
        var byte: UInt8 = 0
        while Darwin.read(fd, &byte, 1) == 1, byte != 0x0A {}
        send(fd, Data(#"{"jsonrpc":"2.0","id":0,"result":{"generation":1}}"#.utf8 + [0x0A]))
        let extra = FrameCodec.encode(channel: 0, kind: .data, payload: junk)
        while let request = readFrame(fd) {
            autoreleasepool {
                guard let call = try? JSON(data: request), let id = call["id"]?.int64 else { return }
                for _ in 0 ..< (call["method"]?.string == "flood" ? count : 1) { send(fd, extra) }
                let reply: JSON = ["jsonrpc": "2.0", "id": .int(id), "result": true]
                send(fd, FrameCodec.encode(channel: 0, kind: .data, payload: reply.data()))
            }
        }
    }

    private static func send(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            var at = 0
            while at < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + at, raw.count - at)
                if n <= 0 { return }
                at += n
            }
        }
    }

    private static func readFrame(_ fd: Int32) -> Data? {
        guard let header = readExactly(fd, FrameCodec.headerSize) else { return nil }
        let length = header[5 ..< 9].reversed().reduce(0) { $0 << 8 | Int($1) }
        return readExactly(fd, length)
    }

    private static func readExactly(_ fd: Int32, _ count: Int) -> Data? {
        var data = Data(count: count)
        var at = 0
        while at < count {
            let n = data.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + at, count - at) }
            if n <= 0 { return nil }
            at += n
        }
        return data
    }
}
