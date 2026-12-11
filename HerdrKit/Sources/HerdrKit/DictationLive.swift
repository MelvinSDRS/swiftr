import Foundation

/// A dictation transcribed while it's said (Cohere Transcribe 2 Nano, on the GPU): every couple of seconds, the
/// sound not yet kept goes through the model, and each run keeps for good the sentences that more speech
/// follows, cut at the pause after them; a long sentence, at a pause two runs agree on. Once the key is up, only
/// the sound after the last cut is left.
public enum DictationLive {
    public typealias Word = (word: String, start: Double, end: Double)

    /// The word where a run's transcript can stop for good: the last that ends a sentence, followed by a word
    /// that starts one after a pause of `gap` seconds or more, where `fits` (the sound there). nil when there's
    /// none: the run keeps nothing.
    public static func lastSentenceEnd(_ words: [Word], gap: Double = 0.15, where fits: (Int) -> Bool = { _ in true }) -> Int? {
        guard words.count >= 2 else { return nil }
        for i in stride(from: words.count - 2, through: 0, by: -1) {
            let next = words[i + 1]
            if endsSentence(words[i].word), startsSentence(next.word), next.start - words[i].end >= gap, fits(i) { return i }
        }
        return nil
    }

    /// How many words `words` and the run before it on the same sound heard alike, from the start.
    public static func agreement(_ words: [Word], _ previous: [Word]?) -> Int {
        guard let previous else { return 0 }
        var agreed = 0
        while agreed < min(words.count, previous.count), words[agreed].word == previous[agreed].word { agreed += 1 }
        return agreed
    }

    /// Where a long sentence can stop for good: the last pause of `gap` seconds or more between two words both
    /// runs heard alike, `words` and the run before it on the same sound, where `fits`. nil when there's none.
    public static func lastAgreedPause(_ words: [Word], previous: [Word], gap: Double = 0.3,
                                       where fits: (Int) -> Bool = { _ in true }) -> Int? {
        let agreed = agreement(words, previous)
        guard agreed >= 2 else { return nil }
        for i in stride(from: agreed - 2, through: 0, by: -1) where words[i + 1].start - words[i].end >= gap && fits(i) {
            return i
        }
        return nil
    }

    /// Where to cut the pause between two words, `from` the end of one to `to` the start of the next (sample
    /// indices, from the words' times): at its start, so the next run hears the whole pause before its first
    /// word. Nano drops a word the sound starts on, and keeps it after a fifth of a second of the room.
    /// A fiftieth of a second is quiet `depth` dB below the speech on each side (its loudest fiftieth within
    /// `reach` samples), and the quiet must last `lead` samples: nil when there's no such pause, as between two
    /// words said in one breath, where the words' times can show a pause that isn't.
    public static func pauseStart(_ samples: [Float], from: Int, to: Int, depth: Float = 20, lead: Int = 4000,
                                  reach: Int = 6400, frame: Int = 320) -> Int? {
        func energy(_ start: Int) -> Float {
            let low = max(0, start), high = min(samples.count, start + frame)
            guard high > low else { return 0 }
            var sum: Float = 0
            for i in low ..< high { sum += samples[i] * samples[i] }
            return sum / Float(high - low)
        }
        func loudest(_ low: Int, _ high: Int) -> Float {
            var best: Float = 0
            var start = max(0, low)
            while start + frame <= min(samples.count, high) {
                best = max(best, energy(start))
                start += frame / 2
            }
            return best
        }
        let loud = min(loudest(from - reach, from), loudest(to, to + reach))
        guard loud > 0 else { return nil }
        let quiet = loud / pow(10, depth / 10)
        let limit = min(samples.count, max(to, from) + reach)
        var quietFrom: Int?
        var start = max(0, from)
        while start + frame <= limit {
            if energy(start) <= quiet {
                // A pause starts before the next word.
                if quietFrom == nil {
                    guard start <= max(to, from) else { return nil }
                    quietFrom = start
                }
            } else if let pause = quietFrom {
                if start - pause >= lead { return pause }
                quietFrom = nil
            }
            start += frame / 2
        }
        if let pause = quietFrom, start - pause >= lead { return pause }
        return nil
    }

    /// `text`, the words after a cut, with its first letter as the run that cut wrote it there, in `word`: a
    /// capital after the sentence it kept, none inside one, however the next run, hearing them again, wrote it.
    public static func continuing(_ text: String, like word: String?) -> String {
        guard let word, let index = text.firstIndex(where: \.isLetter), let model = word.first(where: \.isLetter),
              text[index].lowercased() == model.lowercased(), text[index] != model
        else { return text }
        return text.replacingCharacters(in: index ... index, with: String(model))
    }

    /// Whether `text` starts with `word`, as the run that cut before it heard that word: letters and digits
    /// alike, whatever their case. A run that drops or changes the word after a cut shows here.
    public static func startsWith(_ text: String, word: String) -> Bool {
        func key(_ word: Substring?) -> String {
            String((word ?? "").filter { $0.isLetter || $0.isNumber }).lowercased()
        }
        let first = text.split(whereSeparator: \.isWhitespace).first { $0.contains { $0.isLetter || $0.isNumber } }
        return key(first) == key(Substring(word))
    }

    public static func endsSentence(_ word: String) -> Bool {
        let closed = word.reversed().drop { "\"'”’»)]".contains($0) }
        guard let last = closed.first else { return false }
        return ".!?…。！？".contains(last)
    }

    static func startsSentence(_ word: String) -> Bool {
        let opened = word.drop { "\"'“‘«([¿¡".contains($0) }
        guard let first = opened.first else { return false }
        return first.isUppercase || first.isNumber
    }

    /// The texts of the runs as one: a space between two, but after a sentence in Chinese or Japanese.
    public static func join(_ pieces: [String]) -> String {
        var text = ""
        for piece in pieces.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !piece.isEmpty {
            if let last = text.unicodeScalars.last, !isWideScript(last) { text += " " }
            text += piece
        }
        return text
    }

    private static func isWideScript(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000 ... 0x30FF, 0x3400 ... 0x4DBF, 0x4E00 ... 0x9FFF, 0xFF00 ... 0xFFEF: true
        default: false
        }
    }
}
