import Foundation
import Testing
@testable import HerdrKit

/// Cohere's Nano turned into CohereMetal's files: the parts that decide whether they match export.py's to the bit.
@Suite struct CohereConvertTests {
    private func file(_ text: String) throws -> CohereConvert.JSONFile {
        CohereConvert.JSONFile(values: try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]), name: "test.json")
    }

    @Test func halfRoundsAsNumPyDoes() {
        func half(_ x: Float) -> UInt16? { CohereConvert.Half.bits(fromFloatBits: x.bitPattern) }
        #expect(half(1) == 0x3C00)
        #expect(half(-2) == 0xC000)
        #expect(half(1.0 / 3) == 0x3555)
        #expect(half(65504) == 0x7BFF)
        // Ties go to even: between 1 and the next half, and between 0 and the smallest subnormal.
        #expect(half(1 + 0x1p-11) == 0x3C00)
        #expect(half(1 + 0x1.8p-11) == 0x3C01)
        #expect(half(0x1p-25) == 0x0000)
        #expect(half(0x1.8p-25) == 0x0001)
        #expect(half(0x1p-24) == 0x0001)
        #expect(half(0x1p-14) == 0x0400)
        #expect(half(-0x1p-30) == 0x8000)
        // Too large for a half, or no number: the weight can't be kept.
        #expect(half(65520) == nil)
        #expect(half(.infinity) == nil)
        #expect(half(.nan) == nil)
    }

    @Test func melFiltersAreTransformersToTheBit() {
        let filters = CohereConvert.melFilters(bins: 128, fftSize: 512, sampleRate: 16000)
        #expect(filters.count == 128 * 257)
        // Values of the reference export, made by transformers' feature extractor.
        #expect(filters[0 * 257 + 1].bitPattern == 0x3CE8_7805)
        #expect(filters[1 * 257 + 2].bitPattern == 0x3C65_302B)
        #expect(filters[127 * 257 + 250].bitPattern == 0x3BAB_2748)
        #expect(filters[0].bitPattern == 0)
        #expect(filters.filter { $0 != 0 }.count == 504)
    }

    @Test func hannWindowRisesFromZeroToOne() {
        let window = CohereConvert.hannWindow(400)
        #expect(window.count == 400)
        #expect(window[0] == 0)
        #expect(abs(window[399]) < 1e-6)
        #expect(window[199] > 0.9999 && abs(window[199] - window[200]) < 1e-6)
    }

    @Test func permutedSwapsTheAxesOfEachRow() {
        // Two rows of 2 × 3: [[1, 2, 3], [4, 5, 6]] becomes [[1, 4], [2, 5], [3, 6]].
        #expect(CohereConvert.permuted([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12], rows: 2, outer: 2, inner: 3)
            == [1, 4, 2, 5, 3, 6, 7, 10, 8, 11, 9, 12])
    }

    @Test func batchNormFoldsIntoTheConvolution() {
        let (weight, bias) = CohereConvert.foldBatchNorm(weight: [1, 2, 3, 4], bias: [1, -1], gamma: [2, 1], beta: [0.5, 0],
                                                         mean: [1, 1], variance: [3, 0], taps: 2)
        let eps: Float = 1e-5
        let s0 = 2 / (3 + eps).squareRoot(), s1 = 1 / eps.squareRoot()
        #expect(weight == [1 * s0, 2 * s0, 3 * s1, 4 * s1])
        #expect(bias == [0 * s0 + 0.5, -2 * s1])
    }

    @Test func promptsFollowTheProcessorsTemplate() throws {
        let processor = try file(#"""
            {"prompt_template": ["▁", "<|startoftranscript|>", "<|{transcript_mode}|>", "<|{language}|>"],
             "prompt_slots": {"language": {"values": ["en", "fr"], "auto": "unklang"},
                              "transcript_mode": {"values": ["verbatim", "clean"]}}}
            """#)
        let tokenizer = try file(#"""
            {"model": {"vocab": {"▁": 9, "a": 10}},
             "added_tokens": [{"id": 3, "content": "<|unklang|>"}, {"id": 4, "content": "<|startoftranscript|>"},
                              {"id": 5, "content": "<|verbatim|>"}, {"id": 6, "content": "<|clean|>"},
                              {"id": 7, "content": "<|en|>"}, {"id": 8, "content": "<|fr|>"}]}
            """#)
        let prompts = try CohereConvert.prompts(processor: processor, tokenizer: tokenizer, vocab: 16)
        #expect(prompts.count == 3)
        #expect(prompts["fr"]?["clean"] == [9, 4, 6, 8])
        #expect(prompts["auto"]?["verbatim"] == [9, 4, 5, 3])
        #expect(throws: CohereConvert.Failure.unexpected("the prompt token ▁ isn't in its vocabulary")) {
            try CohereConvert.prompts(processor: processor, tokenizer: tokenizer, vocab: 9)
        }
    }

    @Test func vocabularyNamesEveryIDAndTheSpecialOnes() throws {
        let tokenizer = try file(#"""
            {"model": {"vocab": {"a": 0, "b": 1, "<|x|>": 2}},
             "added_tokens": [{"id": 3, "content": "<|y|>"}, {"id": 2, "content": "<|x|>"}]}
            """#)
        let vocabulary = try CohereConvert.vocabulary(tokenizer, count: 4)
        #expect(vocabulary["pieces"] as? [String] == ["a", "b", "<|x|>", "<|y|>"])
        #expect(vocabulary["special"] as? [Int] == [2, 3])
        #expect(throws: CohereConvert.Failure.unexpected("its vocabulary has gaps")) {
            try CohereConvert.vocabulary(tokenizer, count: 5)
        }
    }

    @Test func theFilesAreMadeOncePerRevision() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "cohere-convert-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(throws: CohereConvert.Failure.missing("model.safetensors")) {
            try CohereConvert.bundle(in: folder, revision: "a") { _, _ in }
        }
        try Data().write(to: folder.appending(path: "model.safetensors"))
        var runs = 0
        let convert: (URL, URL) throws -> Void = { _, output in
            runs += 1
            try Data("weights".utf8).write(to: output.appending(path: "weights.bin"))
        }
        let bundle = try CohereConvert.bundle(in: folder, revision: "a", converter: convert)
        #expect(bundle.lastPathComponent == CohereConvert.bundleName)
        #expect(FileManager.default.fileExists(atPath: bundle.appending(path: "weights.bin").path))
        _ = try CohereConvert.bundle(in: folder, revision: "a", converter: convert)
        #expect(runs == 1)
        // A model of another revision: its files are made again.
        _ = try CohereConvert.bundle(in: folder, revision: "b", converter: convert)
        #expect(runs == 2)
    }

    @Test func aFailedConversionLeavesNothingHalfMade() throws {
        struct Stop: Error {}
        let folder = FileManager.default.temporaryDirectory.appending(path: "cohere-convert-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder.appending(path: "model.safetensors"))
        #expect(throws: Stop.self) {
            try CohereConvert.bundle(in: folder, revision: "a") { _, output in
                try Data("half".utf8).write(to: output.appending(path: "weights.bin"))
                throw Stop()
            }
        }
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(left == ["model.safetensors"])
    }
}
