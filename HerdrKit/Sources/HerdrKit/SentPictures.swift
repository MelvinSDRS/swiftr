import CryptoKit
import Foundation
import Synchronization

/// Copies of the pictures agents send to the person. A transcript only says
/// where such a picture was, and agents write one capture after another to
/// the same path: without a copy, an old message shows the newest one.
///
/// A copy is kept by what it holds (the SHA-256 Claude Code notes with each
/// file it sends): `<folder>/<sha256>/<file name>`.
public enum SentPictures {
    /// Copies go this long after the picture was sent.
    public static let kept: TimeInterval = 30 * 86400

    /// Where copies go; the app sets it. None are made without it.
    public static var folder: URL? {
        get { store.withLock { $0 } }
        set { store.withLock { $0 = newValue } }
    }

    private static let store = Mutex<URL?>(nil)

    /// The picture sent from `path`: its copy, made now if the file still
    /// holds what was sent; else the file at `path`, whatever it holds.
    static func picture(path: String, sha256: String?, size: Int?, sent: Date) -> TranscriptImage {
        let file = URL(filePath: path)
        guard let folder, let sha256, sha256.count == 64, sha256.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              !["", "/", ".", ".."].contains(file.lastPathComponent)
        else { return TranscriptImage(url: file) }
        let home = folder.appending(path: sha256, directoryHint: .isDirectory)
        let copy = home.appending(path: file.lastPathComponent, directoryHint: .notDirectory)
        let fm = FileManager.default
        if fm.fileExists(atPath: copy.path) {
            date(home, sent)
            return TranscriptImage(url: copy)
        }
        guard Date().timeIntervalSince(sent) < kept else { return TranscriptImage(url: file) }
        let source = file.resolvingSymlinksInPath()
        guard let found = (try? fm.attributesOfItem(atPath: source.path))?[.size] as? Int, size == nil || size == found
        else { return TranscriptImage(url: file) }
        // Copied first (a clone, on the same disk), then checked: the agent
        // may write the file again meanwhile.
        let draft = folder.appending(path: ".new-" + UUID().uuidString, directoryHint: .notDirectory)
        defer { try? fm.removeItem(at: draft) }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: draft)
            guard try hash(draft) == sha256.lowercased() else { return TranscriptImage(url: file) }
            try fm.createDirectory(at: home, withIntermediateDirectories: true)
            // Another reader of the same line may have put it there first.
            do { try fm.moveItem(at: draft, to: copy) } catch { guard fm.fileExists(atPath: copy.path) else { throw error } }
        } catch {
            return TranscriptImage(url: file)
        }
        date(home, sent, fresh: true)
        return TranscriptImage(url: copy)
    }

    /// Removes the copies of pictures last sent more than `kept` ago.
    public static func removeOld(now: Date = Date()) {
        guard let folder else { return }
        let fm = FileManager.default
        for entry in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            guard let date = modified(entry), now.timeIntervalSince(date) >= kept else { continue }
            try? fm.removeItem(at: entry)
        }
    }

    /// A copy's folder carries the date the picture was last sent.
    private static func date(_ home: URL, _ sent: Date, fresh: Bool = false) {
        if !fresh, let had = modified(home), had >= sent { return }
        try? FileManager.default.setAttributes([.modificationDate: sent], ofItemAtPath: home.path)
    }

    private static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private static func hash(_ file: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Follows conversations on this Mac, shown or not, to copy each picture as
/// it is sent: once the person opens the conversation, the agent may have
/// written another one over it.
@MainActor public final class SentPictureWatch {
    private var following: [String: Task<Void, Never>] = [:]

    /// The first look at a transcript: about this many lines from its end.
    nonisolated static let tailLines = 1500
    nonisolated static let tailBytes = 16 << 20

    public init() {}

    /// Follows these transcripts, and no others.
    public func follow(_ paths: Set<String>) {
        for (path, task) in following where !paths.contains(path) {
            task.cancel()
            following[path] = nil
        }
        for path in paths where following[path] == nil {
            following[path] = Task.detached(priority: .utility) { await Self.follow(path) }
        }
    }

    private nonisolated static func follow(_ path: String) async {
        let file = TranscriptFile(url: URL(filePath: path))
        while !Task.isCancelled {
            // No file until the first message: looked for again below.
            if let lines = try? await file.openTail(lines: tailLines, maxBytes: tailBytes) {
                keep(lines)
                for await _ in changes(of: path) {
                    // Replaced or cut: opened again.
                    guard let lines = try? await file.readNew() else { break }
                    keep(lines)
                }
            }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// Reading a line makes the copies of what it sent.
    nonisolated static func keep(_ lines: [Data]) {
        for line in lines where line.range(of: mark) != nil { _ = Transcript.read(line) }
    }

    /// Only the line of a file sent holds this; quoted in another, its quotes are escaped.
    private nonisolated static let mark = Data(#""content_sha256":""#.utf8)

    /// Once at the start (lines may have come since the file was read), then
    /// at each write; ends when the file is removed or replaced.
    private nonisolated static func changes(of path: String) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { out in
            let fd = Darwin.open(path, O_EVTONLY)
            guard fd >= 0 else { return out.finish() }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename],
                                                                   queue: .global(qos: .utility))
            source.setEventHandler {
                out.yield()
                if !source.data.isDisjoint(with: [.delete, .rename]) { out.finish() }
            }
            source.setCancelHandler { Darwin.close(fd) }
            out.onTermination = { _ in source.cancel() }
            source.resume()
            out.yield()
        }
    }
}
