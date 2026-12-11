import Foundation
import Testing
@testable import HerdrKit

/// A dictation transcribed while it's said: where a run may stop for good, where the sound is cut, how the runs join.
@Suite struct DictationLiveTests {
    private func words(_ text: String, gaps: [Int: Double] = [:]) -> [DictationLive.Word] {
        // Each word lasts 0.3 s, 0.05 s after the one before, or later where `gaps` says.
        var at = 0.0
        return text.split(separator: " ").enumerated().map { index, word in
            at += gaps[index] ?? 0.05
            defer { at += 0.3 }
            return (String(word), at, at + 0.3)
        }
    }

    @Test func aRunKeepsTheSentencesMoreSpeechFollows() {
        // "Ouvre le fichier." then a pause, then a new sentence still under way.
        let run = words("Ouvre le fichier. Ensuite lance les tests", gaps: [3: 0.4])
        #expect(DictationLive.lastSentenceEnd(run) == 2)
        // The last of two finished sentences, each followed by a pause.
        let two = words("Bonjour. Ouvre le fichier. Ensuite", gaps: [1: 0.3, 4: 0.5])
        #expect(DictationLive.lastSentenceEnd(two) == 3)
    }

    @Test func aRunKeepsNothingUnsure() {
        // The last sentence may go on: nothing after it yet.
        #expect(DictationLive.lastSentenceEnd(words("Ouvre le fichier.")) == nil)
        // No pause after the period: the model may have put it there on its own.
        #expect(DictationLive.lastSentenceEnd(words("Ouvre le fichier. Ensuite")) == nil)
        // A pause, but the next word doesn't start a sentence.
        #expect(DictationLive.lastSentenceEnd(words("Il faut etc. puis la suite", gaps: [3: 0.5])) == nil)
        // A comma ends no sentence.
        #expect(DictationLive.lastSentenceEnd(words("Bon, Alors", gaps: [1: 0.5])) == nil)
        #expect(DictationLive.lastSentenceEnd([]) == nil)
    }

    @Test func aLongSentenceStopsAtAPauseTwoRunsHeardAlike() {
        let before = words("quand il ouvre la fenêtre des réglages pendant un", gaps: [6: 0.4])
        let now = words("quand il ouvre la fenêtre des réglages pendant un téléchargement la barre", gaps: [6: 0.4, 10: 0.5])
        // The pause before "réglages"; the one before "la" comes after what the run before heard.
        #expect(DictationLive.lastAgreedPause(now, previous: before) == 5)
        // The runs part before the pause: nothing sure.
        let other = words("quand il ouvre la fenêtre de réglages pendant un", gaps: [6: 0.4])
        #expect(DictationLive.lastAgreedPause(now, previous: other) == nil)
        // No pause long enough.
        #expect(DictationLive.lastAgreedPause(words("a b c d"), previous: words("a b c d")) == nil)
        #expect(DictationLive.lastAgreedPause(now, previous: []) == nil)
    }

    @Test func theCutGoesWhereThePauseStarts() {
        // Words at -20 dBFS until 8000 and from `next` on; between them, the first word's tail (-34 dBFS) to 8800,
        // then `level`.
        func sound(gap level: Float, next: Int = 16000, after: Float = 0.1) -> [Float] {
            (0 ..< 24000).map { i -> Float in
                let amplitude: Float = i < 8000 ? 0.1 : i < 8800 ? 0.02 : i < next ? level : after
                return i % 2 == 0 ? amplitude : -amplitude
            }
        }
        // A room at -60 dBFS: past the tail, the whole pause goes before the next word.
        #expect(DictationLive.pauseStart(sound(gap: 0.001), from: 8000, to: 16000) == 8800)
        // A breath at -30 dBFS is no pause.
        #expect(DictationLive.pauseStart(sound(gap: 0.03), from: 8000, to: 16000) == nil)
        // Too short a pause: the next word would come too soon after the cut.
        #expect(DictationLive.pauseStart(sound(gap: 0.001, next: 11000), from: 8000, to: 11000) == nil)
        // No speech after it to measure against.
        #expect(DictationLive.pauseStart(sound(gap: 0.001, after: 0), from: 8000, to: 16000) == nil)
        // The test runs where the sound allows it only.
        let run = words("Ouvre le fichier. Ensuite lance les tests", gaps: [3: 0.4])
        #expect(DictationLive.lastSentenceEnd(run, where: { _ in false }) == nil)
    }

    @Test func theWordAfterACutIsChecked() {
        #expect(DictationLive.startsWith("Et de son identité.", word: "et"))
        #expect(DictationLive.startsWith("« Ensuite, lance", word: "Ensuite,"))
        #expect(!DictationLive.startsWith("De son identité.", word: "et"))
        #expect(!DictationLive.startsWith("", word: "et"))
        #expect(DictationLive.agreement(words("a b c"), words("a b d")) == 2)
        #expect(DictationLive.agreement(words("a b c"), nil) == 0)
    }

    @Test func wordsAfterACutKeepTheirCase() {
        #expect(DictationLive.continuing("La barre repart.", like: "la") == "la barre repart.")
        #expect(DictationLive.continuing("« La barre", like: "la") == "« la barre")
        #expect(DictationLive.continuing("Paraguay a réussi.", like: "Paraguay") == "Paraguay a réussi.")
        // After a sentence kept: the run that heard « trop tôt, parce » again.
        #expect(DictationLive.continuing("parce que la durée", like: "Parce") == "Parce que la durée")
        // Another word than the one heard there: left as it came.
        #expect(DictationLive.continuing("Ensuite lance.", like: "puis") == "Ensuite lance.")
        #expect(DictationLive.continuing("Ensuite lance.", like: nil) == "Ensuite lance.")
        #expect(DictationLive.continuing("", like: "la").isEmpty)
    }

    @Test func sentencesEndWithTheirMarksAndQuotes() {
        #expect(DictationLive.endsSentence("fini."))
        #expect(DictationLive.endsSentence("vraiment ?"))
        #expect(DictationLive.endsSentence("fini.»"))
        #expect(DictationLive.endsSentence("fini…"))
        #expect(DictationLive.endsSentence("(fini.)"))
        #expect(!DictationLive.endsSentence("fini,"))
        #expect(DictationLive.startsSentence("Ensuite"))
        #expect(DictationLive.startsSentence("«Ensuite"))
        #expect(DictationLive.startsSentence("2"))
        #expect(!DictationLive.startsSentence("ensuite"))
    }

    @Test func runsJoinWithASpace() {
        #expect(DictationLive.join(["Ouvre le fichier.", "Ensuite lance les tests."]) == "Ouvre le fichier. Ensuite lance les tests.")
        #expect(DictationLive.join(["", " Bonjour. ", ""]) == "Bonjour.")
        #expect(DictationLive.join(["打开文件。", "然后运行测试。"]) == "打开文件。然后运行测试。")
        #expect(DictationLive.join([]).isEmpty)
    }
}
