import Accelerate
import Foundation

/// Turns Cohere Transcribe 2.0 Nano as Cohere publishes it (CohereLabs/cohere-transcribe-2.0-nano: a bf16
/// `model.safetensors` and its JSON files) into the files CohereMetal reads: `weights.bin`, `index.json`,
/// `vocab.json` and `alignment.json`. A port of cohere-metal's `tools/export.py`, so a Mac needs no Python.
///
/// On the way, as there: each conv module's BatchNorm folds into its depthwise convolution; Q, K and V join in one
/// matrix per attention, gate and up in one per feed-forward; the decoder's cross-attention K and V take in the
/// encoder-to-decoder projection; the timestamp heads' convolutions become [out, tap × in] matrices.
public enum CohereConvert {
    /// Goes up whenever the files it writes change, so those of an older version are made again.
    public static let version = 1

    /// Where the engine's files go, inside the model's folder.
    public static let bundleName = "metal"

    public enum Failure: LocalizedError, Equatable {
        case missing(String)
        case unexpected(String)

        public var errorDescription: String? {
            switch self {
            case .missing(let what): "Cohere Transcribe 2 Nano is incomplete: \(what) is missing."
            case .unexpected(let what): "This isn't the Cohere Transcribe 2 Nano Swiftr knows: \(what)."
            }
        }
    }

    /// The engine's files for the model downloaded into `folder`, made first when they're missing or come from
    /// another version of this converter or another `revision` of the model. They go in a folder of their own
    /// that appears whole or not at all, so a quit halfway leaves nothing the engine would read.
    public static func bundle(in folder: URL, revision: String,
                              converter: (_ model: URL, _ output: URL) throws -> Void = { try CohereConvert.convert(model: $0, into: $1) })
        throws -> URL
    {
        let manager = FileManager.default
        let bundle = folder.appending(path: bundleName, directoryHint: .isDirectory)
        let stamp = "\(version)\n\(revision)\n"
        if let made = try? String(contentsOf: bundle.appending(path: stampName), encoding: .utf8), made == stamp {
            return bundle
        }
        guard manager.fileExists(atPath: folder.appending(path: "model.safetensors").path) else {
            throw Failure.missing("model.safetensors")
        }
        let partial = folder.appending(path: bundleName + ".partial", directoryHint: .isDirectory)
        try? manager.removeItem(at: partial)
        try manager.createDirectory(at: partial, withIntermediateDirectories: true)
        do {
            try converter(folder, partial)
            try Data(stamp.utf8).write(to: partial.appending(path: stampName))
            try? manager.removeItem(at: bundle)
            try manager.moveItem(at: partial, to: bundle)
        } catch {
            try? manager.removeItem(at: partial)
            throw error
        }
        return bundle
    }

    private static let stampName = ".converted"

    /// Writes the engine's four files into `output` (made if needed) from the model's files in `model`.
    public static func convert(model: URL, into output: URL) throws {
        let config = try JSONFile(model.appending(path: "config.json"))
        let processor = try JSONFile(model.appending(path: "processor_config.json"))
        let generation = try JSONFile(model.appending(path: "generation_config.json"))
        let tokenizer = try JSONFile(model.appending(path: "tokenizer.json"))
        let aligner = try JSONFile(model.appending(path: "alignment_tokenizer/tokenizer.json"))
        let settings = try Settings(config: config, processor: processor, generation: generation)
        let weights = try SafeTensors(model.appending(path: "model.safetensors"))

        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let writer = try BundleWriter(output.appending(path: "weights.bin"))
        try writeTensors(weights, settings: settings, into: writer)
        let alignment = try alignmentVocabulary(aligner, settings: settings)
        try writeTimestampHeads(weights, settings: settings, into: writer)
        try writer.finish()

        var index = settings.json
        index["prompts"] = try prompts(processor: processor, tokenizer: tokenizer, vocab: settings.vocab)
        index["align"] = settings.alignJSON(blank: alignment.blank)
        try write(["config": index, "tensors": writer.index], to: output.appending(path: "index.json"))
        try write(vocabulary(tokenizer, count: settings.vocab), to: output.appending(path: "vocab.json"))
        try write(alignment.json, to: output.appending(path: "alignment.json"))
    }

    // MARK: Tensors

    /// Every tensor but the timestamp heads', in export.py's order, so every offset is the same as there.
    private static func writeTensors(_ w: SafeTensors, settings s: Settings, into out: BundleWriter) throws {
        let D = s.encDim, F = s.encFFN, C = s.subChannels

        // Mel front end: fp32 tables, computed as the feature extractor computes them.
        try out.f32("mel.filters", melFilters(bins: s.bins, fftSize: s.nFFT, sampleRate: s.sampleRate), shape: [s.bins, s.nFFT / 2 + 1])
        try out.f32("mel.window", hannWindow(s.win), shape: [s.win])

        // Subsampler
        let p = "encoder.pre_encode."
        try out.f32("sub.conv0.w", w.floats(p + "conv.0.weight", [C, 1, 3, 3]), shape: [C, 9])
        try out.f32("sub.conv0.b", w.floats(p + "conv.0.bias", [C]), shape: [C])
        try out.f32("sub.dw1.w", w.floats(p + "conv.2.weight", [C, 1, 3, 3]), shape: [C, 9])
        try out.f32("sub.dw1.b", w.floats(p + "conv.2.bias", [C]), shape: [C])
        try out.f16("sub.pw1.w", w.half(p + "conv.3.weight", [C, C, 1, 1]), shape: [C, C])
        try out.f32("sub.pw1.b", w.floats(p + "conv.3.bias", [C]), shape: [C])
        try out.f32("sub.dw2.w", w.floats(p + "conv.5.weight", [C, 1, 3, 3]), shape: [C, 9])
        try out.f32("sub.dw2.b", w.floats(p + "conv.5.bias", [C]), shape: [C])
        try out.f16("sub.pw2.w", w.half(p + "conv.6.weight", [C, C, 1, 1]), shape: [C, C])
        try out.f32("sub.pw2.b", w.floats(p + "conv.6.bias", [C]), shape: [C])
        // PyTorch flattens (channel, mel bin) as channel × 16 + bin; the engine keeps activations channel-last,
        // so the columns go in bin × 256 + channel order.
        let bins = s.bins / 8
        let subOut = try w.half(p + "out.weight", [D, C * bins])
        try out.f16("sub.out.w", permuted(subOut, rows: D, outer: C, inner: bins), shape: [D, C * bins])
        try out.f32("sub.out.b", w.floats(p + "out.bias", [D]), shape: [D])

        // Encoder blocks
        for i in 0..<s.encLayers {
            let p = "encoder.layers.\(i).", o = "enc.\(i)."
            for (ff, short) in [("feed_forward1", "ff1"), ("feed_forward2", "ff2")] {
                let f = p + ff + "."
                try out.f16(o + short + ".gu.w", w.half(f + "gate_proj.weight", [F, D]) + w.half(f + "up_proj.weight", [F, D]), shape: [2 * F, D])
                try out.f32(o + short + ".gu.b", w.floats(f + "gate_proj.bias", [F]) + w.floats(f + "up_proj.bias", [F]), shape: [2 * F])
                try out.f16(o + short + ".down.w", w.half(f + "down_proj.weight", [D, F]), shape: [D, F])
                try out.f32(o + short + ".down.b", w.floats(f + "down_proj.bias", [D]), shape: [D])
            }
            let a = p + "self_attn."
            try out.f16(o + "attn.qkv.w", w.half(a + "linear_q.weight", [D, D]) + w.half(a + "linear_k.weight", [D, D])
                + w.half(a + "linear_v.weight", [D, D]), shape: [3 * D, D])
            try out.f16(o + "attn.o.w", w.half(a + "linear_out.weight", [D, D]), shape: [D, D])
            try out.f32(o + "attn.o.b", w.floats(a + "linear_out.bias", [D]), shape: [D])
            try out.f32(o + "attn.qn", w.floats(a + "q_norm.weight", [s.encHeadDim]), shape: [s.encHeadDim])
            try out.f32(o + "attn.kn", w.floats(a + "k_norm.weight", [s.encHeadDim]), shape: [s.encHeadDim])
            let c = p + "conv."
            try out.f16(o + "conv.pw1.w", w.half(c + "pointwise_conv1.weight", [2 * D, D, 1]), shape: [2 * D, D])
            try out.f32(o + "conv.pw1.b", w.floats(c + "pointwise_conv1.bias", [2 * D]), shape: [2 * D])
            // BatchNorm (eval) folded into the depthwise conv: y = (conv(x) - mean) × g / sqrt(var + eps) + beta
            let K = s.convKernel
            let (dw, db) = foldBatchNorm(weight: try w.floats(c + "depthwise_conv.weight", [D, 1, K]),
                                         bias: try w.floats(c + "depthwise_conv.bias", [D]),
                                         gamma: try w.floats(c + "batch_norm.weight", [D]),
                                         beta: try w.floats(c + "batch_norm.bias", [D]),
                                         mean: try w.floats(c + "batch_norm.running_mean", [D]),
                                         variance: try w.floats(c + "batch_norm.running_var", [D]), taps: K)
            try out.f32(o + "conv.dw.w", dw, shape: [D, K])
            try out.f32(o + "conv.dw.b", db, shape: [D])
            try out.f16(o + "conv.pw2.w", w.half(c + "pointwise_conv2.weight", [D, D, 1]), shape: [D, D])
            try out.f32(o + "conv.pw2.b", w.floats(c + "pointwise_conv2.bias", [D]), shape: [D])
            for n in ["norm_feed_forward1", "norm_self_att", "norm_conv", "norm_feed_forward2"] {
                try out.f32(o + n, w.floats(p + n + ".weight", [D]), shape: [D])
            }
        }
        try out.f32("enc.out_norm", w.floats("encoder.final_norm.weight", [D]), shape: [D])

        // Decoder. Its output head is tied to the embedding: the file holds the embedding alone.
        let M = s.decDim, kv = s.decKVHeads * s.decHeadDim, G = s.decFFN
        let d = "transf_decoder._decoder."
        let bridge = try w.floats(d + "encoder_bridge.weight", [M, D])
        try out.f16("dec.embed", w.half(d + "embedding.token_embedding.weight", [s.vocab, M]), shape: [s.vocab, M])
        for i in 0..<s.decLayers {
            let p = d + "layers.\(i).", o = "dec.\(i)."
            let a = p + "self_attention."
            try out.f16(o + "self.qkv.w", w.half(a + "q_proj.weight", [M, M]) + w.half(a + "k_proj.weight", [kv, M])
                + w.half(a + "v_proj.weight", [kv, M]), shape: [M + 2 * kv, M])
            try out.f16(o + "self.o.w", w.half(a + "o_proj.weight", [M, M]), shape: [M, M])
            try out.f32(o + "self.qn", w.floats(a + "q_norm.weight", [s.decHeadDim]), shape: [s.decHeadDim])
            try out.f32(o + "self.kn", w.floats(a + "k_norm.weight", [s.decHeadDim]), shape: [s.decHeadDim])
            let x = p + "cross_attention."
            try out.f16(o + "cross.q.w", w.half(x + "q_proj.weight", [M, M]), shape: [M, M])
            // K and V read the encoder through the bridge (no bias): their products with it are exact.
            let k = try product(w.floats(x + "k_proj.weight", [M, M]), bridge, m: M, k: M, n: D)
            let v = try product(w.floats(x + "v_proj.weight", [M, M]), bridge, m: M, k: M, n: D)
            try out.f16(o + "cross.kv.w", Half.from(k + v, name: o + "cross.kv.w"), shape: [2 * M, D])
            try out.f16(o + "cross.o.w", w.half(x + "o_proj.weight", [M, M]), shape: [M, M])
            try out.f32(o + "cross.qn", w.floats(x + "q_norm.weight", [s.decHeadDim]), shape: [s.decHeadDim])
            try out.f32(o + "cross.kn", w.floats(x + "k_norm.weight", [s.decHeadDim]), shape: [s.decHeadDim])
            try out.f16(o + "mlp.gu.w", w.half(p + "ffn.gate_proj.weight", [G, M]) + w.half(p + "ffn.up_proj.weight", [G, M]), shape: [2 * G, M])
            try out.f16(o + "mlp.down.w", w.half(p + "ffn.down_proj.weight", [M, G]), shape: [M, G])
            for (from, to) in [("self_norm", "input_layernorm"), ("cross_norm", "post_attention_layernorm"), ("ffn_norm", "final_layernorm")] {
                try out.f32(o + to, w.floats(p + from + ".weight", [M]), shape: [M])
            }
        }
        try out.f32("dec.norm", w.floats(d + "final_norm.weight", [M]), shape: [M])
    }

    /// The word timestamp heads, last: every tensor before them keeps its offset.
    private static func writeTimestampHeads(_ w: SafeTensors, settings s: Settings, into out: BundleWriter) throws {
        let D = s.encDim, H = s.alignHidden, K = s.alignKernel
        let head = "aux_ctc.heads.\(s.ctcLayer).net.1."
        try out.f16("align.ctc.w", w.half(head + "weight", [s.classes, D, 1]), shape: [s.classes, D])
        try out.f32("align.ctc.b", w.floats(head + "bias", [s.classes]), shape: [s.classes])
        let b = "aux_ctc.boundary_head."
        try out.f16("align.proj.enc.w", w.half(b + "enc_proj.weight", [H, D]), shape: [H, D])
        try out.f32("align.proj.enc.b", w.floats(b + "enc_proj.bias", [H]), shape: [H])
        try out.f32("align.proj.sub", w.floats(b + "sub", [s.subsampling, H]), shape: [s.subsampling, H])
        // [256, 128 mel bins, 5 taps] -> [256, tap × 128 + bin]
        let mel = try w.half(b + "mel_proj.weight", [H, s.bins, K])
        try out.f16("align.proj.mel.w", permuted(mel, rows: H, outer: s.bins, inner: K), shape: [H, K * s.bins])
        try out.f32("align.proj.mel.b", w.floats(b + "mel_proj.bias", [H]), shape: [H])
        for i in s.dilations.indices {
            let p = b + "blocks.\(i).", o = "align.wb.\(i)."
            try out.f32(o + "norm.w", w.floats(p + "norm.weight", [H]), shape: [H])
            try out.f32(o + "norm.b", w.floats(p + "norm.bias", [H]), shape: [H])
            // [256, 256 in, 5 taps] -> [256, tap × 256 + in]
            let conv = try w.half(p + "conv.weight", [H, H, K])
            try out.f16(o + "conv.w", permuted(conv, rows: H, outer: H, inner: K), shape: [H, K * H])
            try out.f32(o + "conv.b", w.floats(p + "conv.bias", [H]), shape: [H])
            try out.f16(o + "pw.w", w.half(p + "pw.weight", [H, H, 1]), shape: [H, H])
            try out.f32(o + "pw.b", w.floats(p + "pw.bias", [H]), shape: [H])
        }
        try out.f32("align.cls.w", w.floats(b + "out.weight", [2, H, 1]), shape: [2, H])
        try out.f32("align.cls.b", w.floats(b + "out.bias", [2]), shape: [2])
    }

    /// Rows of `outer × inner` values, each row's two axes swapped: `inner × outer`.
    static func permuted<T>(_ values: [T], rows: Int, outer: Int, inner: Int) -> [T] {
        precondition(values.count == rows * outer * inner)
        var out = values
        for r in 0..<rows {
            let base = r * outer * inner
            for a in 0..<outer {
                for b in 0..<inner {
                    out[base + b * outer + a] = values[base + a * inner + b]
                }
            }
        }
        return out
    }

    /// The depthwise conv's weights and bias with the BatchNorm after it folded in, in fp32 and in export.py's
    /// order of operations, so the values come out the same to the bit.
    static func foldBatchNorm(weight: [Float], bias: [Float], gamma: [Float], beta: [Float], mean: [Float], variance: [Float],
                              taps: Int) -> (weight: [Float], bias: [Float]) {
        let eps: Float = 1e-5  // BatchNorm1d's default, the model's
        var w = weight, b = bias
        for c in bias.indices {
            let scale = gamma[c] / (variance[c] + eps).squareRoot()
            for t in 0..<taps { w[c * taps + t] = weight[c * taps + t] * scale }
            let centered = bias[c] - mean[c]
            let scaled = centered * scale
            b[c] = scaled + beta[c]
        }
        return (w, b)
    }

    /// `a` (m × k) times `b` (k × n), row-major, fp32.
    static func product(_ a: [Float], _ b: [Float], m: Int, k: Int, n: Int) -> [Float] {
        var c = [Float](repeating: 0, count: m * n)
        vDSP_mmul(a, 1, b, 1, &c, 1, vDSP_Length(m), vDSP_Length(n), vDSP_Length(k))
        return c
    }

    // MARK: Mel tables

    /// transformers' `mel_filter_bank` with Slaney's scale and norm, as the feature extractor calls it, transposed
    /// to [bins, fftSize / 2 + 1]: computed in Double and rounded to Float at the same two steps.
    static func melFilters(bins: Int, fftSize: Int, sampleRate: Int) -> [Float] {
        func hertzToMel(_ f: Double) -> Double {
            f >= 1000 ? 15 + log(f / 1000) * (27 / log(6.4)) : 3 * f / 200
        }
        func melToHertz(_ m: Double) -> Double {
            m >= 15 ? 1000 * exp(log(6.4) / 27 * (m - 15)) : 200 * m / 3
        }
        func linspace(_ start: Double, _ stop: Double, _ count: Int) -> [Double] {
            let step = (stop - start) / Double(count - 1)
            var values = (0..<count).map { Double($0) * step + start }
            values[count - 1] = stop
            return values
        }
        let columns = fftSize / 2 + 1
        let edges = linspace(hertzToMel(0), hertzToMel(Double(sampleRate) / 2), bins + 2).map(melToHertz)
        let frequencies = linspace(0, Double(sampleRate / 2), columns)
        var out = [Float](repeating: 0, count: bins * columns)
        for m in 0..<bins {
            let norm = 2 / (edges[m + 2] - edges[m])
            for j in 0..<columns {
                let down = -(edges[m] - frequencies[j]) / (edges[m + 1] - edges[m])
                let up = (edges[m + 2] - frequencies[j]) / (edges[m + 2] - edges[m + 1])
                let lower = min(down, up)
                let triangle = Float(lower > 0 ? lower : 0)
                out[m * columns + j] = Float(Double(triangle) * norm)
            }
        }
        return out
    }

    /// `torch.hann_window(length, periodic=False)`, in Float as PyTorch computes it.
    static func hannWindow(_ length: Int) -> [Float] {
        let step = Float(Double.pi * 2 / Double(length - 1))
        return (0..<length).map { i in
            let angle = Float(i) * step
            return cos(angle) * -0.5 + 0.5
        }
    }

    // MARK: Tokens

    /// prompts[language][mode]: the decoder's first tokens, from the processor's template.
    static func prompts(processor: JSONFile, tokenizer: JSONFile, vocab: Int) throws -> [String: [String: [Int]]] {
        let template = try processor.strings("prompt_template")
        let slots = try processor.object("prompt_slots")
        let languages = try slots.object("language")
        let modes = try slots.object("transcript_mode").strings("values")
        let ids = try tokenIDs(tokenizer)
        var prompts: [String: [String: [Int]]] = [:]
        for language in try languages.strings("values") + ["auto"] {
            let token = try language == "auto" ? languages.string("auto") : language
            for mode in modes {
                let pieces = template.map {
                    $0.replacingOccurrences(of: "{language}", with: token).replacingOccurrences(of: "{transcript_mode}", with: mode)
                }
                prompts[language, default: [:]][mode] = try pieces.map { piece in
                    guard let id = ids[piece], id < vocab else { throw Failure.unexpected("the prompt token \(piece) isn't in its vocabulary") }
                    return id
                }
            }
        }
        return prompts
    }

    /// Every piece of `tokenizer` and its id: the BPE vocabulary, then the added tokens.
    private static func tokenIDs(_ tokenizer: JSONFile) throws -> [String: Int] {
        var ids = try tokenizer.object("model").integers("vocab")
        for token in try tokenizer.objects("added_tokens") {
            ids[try token.string("content")] = try token.int("id")
        }
        return ids
    }

    /// vocab.json: each id's piece, and the ids of the special tokens, for the detokenizer.
    static func vocabulary(_ tokenizer: JSONFile, count: Int) throws -> [String: Any] {
        var pieces = [String?](repeating: nil, count: count)
        for (piece, id) in try tokenizer.object("model").integers("vocab") where id >= 0 && id < count {
            pieces[id] = piece
        }
        var special: [Int] = []
        for token in try tokenizer.objects("added_tokens") {
            let id = try token.int("id")
            guard id >= 0 && id < count else { continue }
            pieces[id] = try token.string("content")
            special.append(id)
        }
        let all = pieces.compactMap { $0 }
        guard all.count == count else { throw Failure.unexpected("its vocabulary has gaps") }
        return ["pieces": all, "special": Array(Set(special)).sorted()]
    }

    /// alignment.json: the word timestamp head's own BPE tokenizer, and which of its classes is the blank.
    static func alignmentVocabulary(_ aligner: JSONFile, settings s: Settings) throws -> (json: [String: Any], blank: Int) {
        let model = try aligner.object("model")
        guard try model.string("type") == "BPE", model.values["byte_fallback"] as? Bool == true,
              model.values["continuing_subword_prefix"] == nil || model.values["continuing_subword_prefix"] is NSNull,
              model.values["end_of_word_suffix"] == nil || model.values["end_of_word_suffix"] is NSNull
        else { throw Failure.unexpected("the alignment tokenizer isn't the plain byte-fallback BPE the engine reads") }
        // Its word-start marker alone is the blank, the head's last class.
        guard let blank = try tokenIDs(aligner)["▁"], blank == s.classes - 1, s.alignAct == "gelu" else {
            throw Failure.unexpected("the word timestamp head isn't the one the engine expects (GELU, the blank last)")
        }
        let merges: [[String]] = try (model.values["merges"] as? [Any] ?? []).map { merge in
            if let pair = merge as? [String], pair.count == 2 { return pair }
            if let joined = merge as? String {
                let pair = joined.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                if pair.count == 2 { return pair }
            }
            throw Failure.unexpected("a merge of the alignment tokenizer reads \(merge)")
        }
        var json: [String: Any] = ["vocab": try model.integers("vocab"), "merges": merges, "blank": blank]
        json["unk"] = model.values["unk_token"] as? String ?? NSNull()
        return (json, blank)
    }

    private static func write(_ object: [String: Any], to url: URL) throws {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]).write(to: url)
    }
}

// MARK: - The model's settings

extension CohereConvert {
    /// What the engine needs from the model's JSON files, checked against Nano's shapes: the engine's kernels
    /// know no other.
    struct Settings {
        let encLayers, encDim, encHeads, encFFN, convKernel, subChannels: Int
        let encEps, encTheta: Double
        let decLayers, decDim, decHeads, decKVHeads, decHeadDim, decFFN, vocab, maxPositions: Int
        let decEps, decTheta: Double
        let eos, maxLength: Int
        let nFFT, hop, win, bins, sampleRate: Int
        let preemphasis, maxClip, overlap: Double
        let minEnergyWindow: Int
        let ctcLayer, boundaryLayer, classes, alignHidden, alignKernel, subsampling, window, minDuration: Int
        let dilations: [Int]
        let penalty: Double
        let alignAct: String

        var encHeadDim: Int { encDim / encHeads }

        init(config: JSONFile, processor: JSONFile, generation: JSONFile) throws {
            let e = try config.object("encoder_config"), d = try config.object("decoder_config")
            let a = try config.object("alignment_head_config"), f = try processor.object("feature_extractor")
            encLayers = try e.int("num_hidden_layers"); encDim = try e.int("hidden_size"); encHeads = try e.int("num_attention_heads")
            encFFN = try e.int("intermediate_size"); convKernel = try e.int("conv_kernel_size")
            subChannels = try e.int("subsampling_conv_channels")
            encEps = try e.double("rms_norm_eps"); encTheta = try e.object("rope_parameters").double("rope_theta")
            decLayers = try d.int("num_hidden_layers"); decDim = try d.int("hidden_size"); decHeads = try d.int("num_attention_heads")
            decKVHeads = try d.int("num_key_value_heads"); decHeadDim = try d.int("head_dim"); decFFN = try d.int("intermediate_size")
            vocab = try d.int("vocab_size"); maxPositions = try d.int("max_position_embeddings")
            decEps = try d.double("rms_norm_eps"); decTheta = try d.object("rope_parameters").double("rope_theta")
            eos = try config.int("eos_token_id"); maxLength = try generation.int("max_length")
            nFFT = try f.int("n_fft"); hop = try f.int("hop_length"); win = try f.int("win_length"); bins = try f.int("feature_size")
            sampleRate = try f.int("sampling_rate"); preemphasis = try f.double("preemphasis")
            maxClip = try f.double("max_audio_clip_s"); overlap = try f.double("overlap_chunk_second")
            minEnergyWindow = f.values["min_energy_window_samples"] == nil ? 1600 : try f.int("min_energy_window_samples")
            ctcLayer = try a.int("word_timestamp_layer"); boundaryLayer = try a.int("word_boundary_layer")
            classes = try a.int("vocab_size"); alignHidden = try a.int("hidden_size"); alignKernel = try a.int("kernel_size")
            dilations = try a.integerList("word_boundary_dilations")
            alignAct = a.values["hidden_act"] as? String ?? "gelu"
            subsampling = try processor.int("subsampling_factor"); window = try processor.int("word_boundary_window_frames")
            penalty = try processor.double("word_boundary_penalty"); minDuration = try processor.int("word_boundary_min_duration_frames")

            let nano = (encLayers, encDim, encHeads, encFFN, convKernel, subChannels) == (24, 768, 8, 2304, 9, 256)
                && (decLayers, decDim, decHeads, decKVHeads) == (4, 1024, 8, 4) && (decHeadDim, decFFN, vocab) == (128, 3072, 16384)
                && (nFFT, hop, win, bins, sampleRate) == (512, 160, 400, 128, 16000)
                && (alignHidden, alignKernel, subsampling, dilations.count) == (256, 5, 8, 4)
            guard nano else { throw Failure.unexpected("its shapes aren't Nano's") }
        }

        /// index.json's config, but for the prompts and the timestamp heads' settings.
        var json: [String: Any] {
            [
                "model": "CohereLabs/cohere-transcribe-2.0-nano",
                "mel": ["n_fft": nFFT, "hop": hop, "win": win, "bins": bins, "preemphasis": preemphasis,
                        "log_guard": pow(2.0, -24.0), "norm_eps": 1e-5, "max_clip_s": maxClip, "overlap_s": overlap,
                        "min_energy_window": minEnergyWindow],
                "encoder": ["layers": encLayers, "dim": encDim, "heads": encHeads, "ffn": encFFN, "conv_kernel": convKernel,
                            "eps": encEps, "rope_theta": encTheta],
                "decoder": ["layers": decLayers, "dim": decDim, "heads": decHeads, "kv_heads": decKVHeads, "head_dim": decHeadDim,
                            "ffn": decFFN, "vocab": vocab, "eps": decEps, "rope_theta": decTheta, "max_positions": maxPositions],
                "eos": eos,
                "max_length": maxLength,
            ]
        }

        func alignJSON(blank: Int) -> [String: Any] {
            ["ctc_layer": ctcLayer, "boundary_layer": boundaryLayer, "classes": classes, "blank": blank, "hidden": alignHidden,
             "kernel": alignKernel, "dilations": dilations, "act": alignAct, "norm_eps": 1e-5, "subsampling": subsampling,
             "window": window, "penalty": penalty, "min_duration": minDuration]
        }
    }

    /// A JSON object read from a file, with errors that say which value was wrong.
    struct JSONFile {
        let values: [String: Any]
        let name: String

        init(_ url: URL) throws {
            guard let data = try? Data(contentsOf: url) else { throw Failure.missing(url.lastPathComponent) }
            guard let values = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Failure.unexpected("\(url.lastPathComponent) isn't a JSON object")
            }
            self.init(values: values, name: url.lastPathComponent)
        }

        init(values: [String: Any], name: String) {
            self.values = values
            self.name = name
        }

        private func value<T>(_ key: String, as type: T.Type) throws -> T {
            guard let value = values[key] as? T else { throw Failure.unexpected("\(name) has no \(key) of the right kind") }
            return value
        }

        func object(_ key: String) throws -> JSONFile { JSONFile(values: try value(key, as: [String: Any].self), name: name + "." + key) }
        func objects(_ key: String) throws -> [JSONFile] {
            try value(key, as: [[String: Any]].self).map { JSONFile(values: $0, name: name + "." + key) }
        }
        func string(_ key: String) throws -> String { try value(key, as: String.self) }
        func strings(_ key: String) throws -> [String] { try value(key, as: [String].self) }
        func double(_ key: String) throws -> Double { try value(key, as: NSNumber.self).doubleValue }
        func integerList(_ key: String) throws -> [Int] { try value(key, as: [NSNumber].self).map(\.intValue) }
        func integers(_ key: String) throws -> [String: Int] { try value(key, as: [String: NSNumber].self).mapValues(\.intValue) }

        func int(_ key: String) throws -> Int {
            let number = try value(key, as: NSNumber.self)
            guard Double(number.intValue) == number.doubleValue else { throw Failure.unexpected("\(name).\(key) isn't a whole number") }
            return number.intValue
        }
    }
}

// MARK: - Reading and writing

extension CohereConvert {
    /// A safetensors file, mapped: bf16 tensors read as Float or as fp16 bits.
    final class SafeTensors {
        private struct Tensor {
            let dtype: String
            let shape: [Int]
            let range: Range<Int>
        }

        private let data: Data
        private let tensors: [String: Tensor]

        init(_ url: URL) throws {
            guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { throw Failure.missing(url.lastPathComponent) }
            guard data.count >= 8 else { throw Failure.unexpected("\(url.lastPathComponent) is too short") }
            let length = data.withUnsafeBytes { Int(UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self))) }
            guard length > 0, length <= data.count - 8,
                  let header = try JSONSerialization.jsonObject(with: data.subdata(in: 8..<(8 + length))) as? [String: Any]
            else { throw Failure.unexpected("\(url.lastPathComponent) has no header") }
            var tensors: [String: Tensor] = [:]
            for (name, entry) in header where name != "__metadata__" {
                guard let entry = entry as? [String: Any], let dtype = entry["dtype"] as? String,
                      let shape = entry["shape"] as? [Int], let offsets = entry["data_offsets"] as? [Int], offsets.count == 2,
                      offsets[0] <= offsets[1], 8 + length + offsets[1] <= data.count
                else { throw Failure.unexpected("\(name) in \(url.lastPathComponent) can't be read") }
                tensors[name] = Tensor(dtype: dtype, shape: shape, range: (8 + length + offsets[0])..<(8 + length + offsets[1]))
            }
            self.data = data
            self.tensors = tensors
        }

        /// The raw bf16 values of `name`, which must have `shape`.
        private func bf16(_ name: String, _ shape: [Int]) throws -> [UInt16] {
            guard let tensor = tensors[name] else { throw Failure.missing("the weights' \(name)") }
            let count = shape.reduce(1, *)
            guard tensor.dtype == "BF16", tensor.shape == shape, tensor.range.count == count * 2 else {
                throw Failure.unexpected("\(name) is \(tensor.dtype) \(tensor.shape), not BF16 \(shape)")
            }
            // Little-endian, as every Mac.
            return data.withUnsafeBytes { raw in
                [UInt16](unsafeUninitializedCapacity: count) { buffer, initialized in
                    UnsafeMutableRawBufferPointer(buffer).copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[tensor.range]))
                    initialized = count
                }
            }
        }

        /// `name` in Float: exact, bf16 being Float's upper half.
        func floats(_ name: String, _ shape: [Int]) throws -> [Float] {
            try bf16(name, shape).map { Float(bitPattern: UInt32($0) << 16) }
        }

        /// `name` as fp16 bits, rounded to nearest even; throws when a value doesn't fit.
        func half(_ name: String, _ shape: [Int]) throws -> [UInt16] {
            let values = try bf16(name, shape)
            var out = [UInt16](repeating: 0, count: values.count)
            for i in values.indices {
                guard let h = Half.bits(fromFloatBits: UInt32(values[i]) << 16) else { throw Failure.unexpected("\(name) overflows fp16") }
                out[i] = h
            }
            return out
        }
    }

    /// weights.bin and its index: each tensor at a 16 KiB boundary, so the engine maps the file straight into GPU
    /// buffers.
    final class BundleWriter {
        static let alignment = 16384

        private let handle: FileHandle
        private var offset = 0
        private(set) var index: [String: [String: Any]] = [:]

        init(_ url: URL) throws {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw Failure.unexpected("\(url.path) can't be written")
            }
            handle = try FileHandle(forWritingTo: url)
        }

        deinit { try? handle.close() }

        func f16(_ name: String, _ values: [UInt16], shape: [Int]) throws {
            precondition(values.count == shape.reduce(1, *), name)
            try put(name, values.map { $0.littleEndian }.withUnsafeBytes { Data($0) }, shape: shape, dtype: "f16")
        }

        func f32(_ name: String, _ values: [Float], shape: [Int]) throws {
            precondition(values.count == shape.reduce(1, *), name)
            try put(name, values.map { $0.bitPattern.littleEndian }.withUnsafeBytes { Data($0) }, shape: shape, dtype: "f32")
        }

        private func put(_ name: String, _ bytes: Data, shape: [Int], dtype: String) throws {
            try pad()
            index[name] = ["offset": offset, "shape": shape, "dtype": dtype]
            try handle.write(contentsOf: bytes)
            offset += bytes.count
        }

        private func pad() throws {
            let gap = (Self.alignment - offset % Self.alignment) % Self.alignment
            guard gap > 0 else { return }
            try handle.write(contentsOf: Data(count: gap))
            offset += gap
        }

        func finish() throws {
            try pad()
            try handle.synchronize()
            try handle.close()
        }
    }

    /// IEEE half precision from Float's bits, as NumPy's `astype(float16)` rounds: to nearest, ties to even.
    enum Half {
        /// nil when the value is too large for fp16, or isn't a number.
        static func bits(fromFloatBits x: UInt32) -> UInt16? {
            let sign = UInt16(truncatingIfNeeded: (x >> 16) & 0x8000)
            let exponent = Int((x >> 23) & 0xFF)
            let mantissa = x & 0x7F_FFFF
            if exponent == 0xFF { return nil }
            let e = exponent - 127 + 15
            if e >= 0x1F { return nil }
            if e <= 0 {
                // fp16 subnormal or zero: the value in units of 2^-24, rounded.
                let shift = 126 - exponent
                guard exponent != 0, shift < 25 else { return sign }
                let full = mantissa | 0x80_0000
                var q = full >> UInt32(shift)
                let rest = full & ((1 << UInt32(shift)) - 1), half = UInt32(1) << UInt32(shift - 1)
                if rest > half || (rest == half && q & 1 == 1) { q += 1 }
                return sign | UInt16(q)
            }
            var h = UInt32(e) << 10 | mantissa >> 13
            let rest = mantissa & 0x1FFF
            if rest > 0x1000 || (rest == 0x1000 && h & 1 == 1) { h += 1 }
            guard h < 0x7C00 else { return nil }
            return sign | UInt16(h)
        }

        static func from(_ values: [Float], name: String) throws -> [UInt16] {
            try values.map { value in
                guard let h = bits(fromFloatBits: value.bitPattern) else { throw Failure.unexpected("\(name) overflows fp16") }
                return h
            }
        }
    }
}
