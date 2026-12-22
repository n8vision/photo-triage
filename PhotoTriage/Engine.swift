// The thinking parts: fingerprints, grouping, the free score, and the AI picker.
// Ported from the web app (app/similarity.py, app/scoring.py, app/llm.py) with the same tested numbers and prompt.
import Foundation
import Photos
import Vision
import Accelerate
import CryptoKit
import AppKit

// MARK: - Fingerprints (Apple Vision "feature print": a list of numbers describing what's in a picture)

final class Fingerprints {
    static let shared = Fingerprints()
    private let lock = NSLock()
    private var vecs: [String: [Float]] = [:]
    private let file = Store.url("fingerprints.bin")
    private(set) var failed = 0

    init() { load() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return vecs.count }
    func snapshot() -> [String: [Float]] { lock.lock(); defer { lock.unlock() }; return vecs }
    func has(_ u: String) -> Bool { lock.lock(); defer { lock.unlock() }; return vecs[u] != nil }
    func get(_ u: String) -> [Float]? { lock.lock(); defer { lock.unlock() }; return vecs[u] }
    func put(_ items: [(String, [Float])]) { lock.lock(); for (u, v) in items { vecs[u] = v }; lock.unlock() }
    func clear() { lock.lock(); vecs = [:]; lock.unlock(); try? FileManager.default.removeItem(at: file) }

    // File: "PTF1", dim, count, then for each: 36 bytes of id + dim floats.
    private func load() {
        guard let d = try? Data(contentsOf: file), d.count >= 12, String(data: d.prefix(4), encoding: .ascii) == "PTF1" else { return }
        let dim = Int(d.subdata(in: 4..<8).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        let n = Int(d.subdata(in: 8..<12).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        let rec = 36 + dim * 4
        guard dim > 0, d.count >= 12 + n * rec else { return }
        var out: [String: [Float]] = [:]; out.reserveCapacity(n)
        d.withUnsafeBytes { raw in
            for i in 0..<n {
                let o = 12 + i * rec
                let id = String(decoding: raw[o..<(o + 36)], as: UTF8.self)
                var v = [Float](repeating: 0, count: dim)
                v.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[(o + 36)..<(o + rec)])) }
                out[id] = v
            }
        }
        lock.lock(); vecs = out; lock.unlock()
    }
    func save() {
        let snap = snapshot()
        guard let dim = snap.first?.value.count else { return }
        var d = Data("PTF1".utf8)
        var dd = Int32(dim), nn = Int32(snap.count)
        d.append(Data(bytes: &dd, count: 4)); d.append(Data(bytes: &nn, count: 4))
        for (u, v) in snap where v.count == dim {
            var id = Array(u.utf8.prefix(36)); while id.count < 36 { id.append(32) }
            d.append(contentsOf: id)
            v.withUnsafeBytes { d.append(contentsOf: $0) }
        }
        try? d.write(to: file, options: .atomic)
    }

    static func compute(_ cg: CGImage) -> [Float]? {
        let req = VNGenerateImageFeaturePrintRequest()
        req.revision = VNGenerateImageFeaturePrintRequestRevision2
        let h = VNImageRequestHandler(cgImage: cg, options: [:])
        do { try h.perform([req]) } catch { return nil }
        guard let obs = req.results?.first else { return nil }
        let n = obs.elementCount
        var v = [Float](repeating: 0, count: n)
        obs.data.withUnsafeBytes { raw in let p = raw.bindMemory(to: Float.self); for i in 0..<n { v[i] = p[i] } }
        var norm: Float = 0; vDSP_svesq(v, 1, &norm, vDSP_Length(n)); norm = sqrt(norm) + 1e-9
        var inv = 1 / norm; vDSP_vsmul(v, 1, &inv, &v, 1, vDSP_Length(n))
        return v
    }

    /// Fingerprint every photo that doesn't have one yet, newest first. Calls back as it goes.
    func build(_ assets: [PHAsset], progress: @escaping (Int, Int) -> Void, batch: @escaping () -> Void) {
        let todo = assets.filter { !has(Lib.uuid($0)) }.reversed().map { $0 }
        let total = todo.count
        guard total > 0 else { progress(0, 0); return }
        var done = 0, sinceSave = 0, fails = 0
        var log: [String] = []
        let chunk = 48
        for start in stride(from: 0, to: total, by: chunk) {
            let part = Array(todo[start..<min(start + chunk, total)])
            var results = [(String, [Float])?](repeating: nil, count: part.count)
            let rl = NSLock()
            DispatchQueue.concurrentPerform(iterations: part.count) { i in
                autoreleasepool {
                    let a = part[i]
                    var cg = PhotoLibrary.shared.cgImage(a, side: 512)
                    var why = ""
                    if cg == nil { (cg, why) = PhotoLibrary.shared.cgImageWithInfo(a, side: 512, network: true) }
                    guard let cg, let v = Fingerprints.compute(cg) else {
                        rl.lock(); fails += 1; if log.count < 60 { log.append("\(Lib.uuid(a)) \(why.isEmpty ? "fingerprint failed" : why)") }; rl.unlock()
                        return
                    }
                    rl.lock(); results[i] = (Lib.uuid(a), v); rl.unlock()
                }
            }
            put(results.compactMap { $0 })
            done += part.count; sinceSave += part.count
            progress(done, total)
            if sinceSave >= 1000 { save(); sinceSave = 0; batch() }
        }
        save(); failed = fails
        try? (["\(Date()): \(fails) of \(total) photos couldn't be looked at"] + log).joined(separator: "\n").write(to: Store.url("scan-problems.log"), atomically: true, encoding: .utf8)
        batch()
    }
}

// MARK: - Grouping (same rules as the web app)

enum Grouper {
    @inline(__always) static func dot(_ a: [Float], _ b: [Float]) -> Float {
        var r: Float = 0; vDSP_dotpr(a, 1, b, 1, &r, vDSP_Length(min(a.count, b.count))); return r
    }

    /// Greedy, in time order. A photo joins the open group it matches best: its average similarity to the group
    /// must reach the threshold, and its nearest member must be at least loosely similar (threshold - 0.10).
    static func find(photos: [PhotoInfo], prints: [String: [Float]], skip: Set<String>,
                     window: Double, threshold: Double, maxGroup: Int = 12) -> [DupGroup] {
        let ps = photos.filter { prints[$0.uuid] != nil && !skip.contains($0.uuid) }.sorted { $0.date < $1.date }
        let t = Float(threshold)
        var open: [[Int]] = [], all: [[Int]] = []
        for (j, p) in ps.enumerated() {
            var still: [[Int]] = []
            for g in open {
                if p.date.timeIntervalSince(ps[g.last!].date) <= window { still.append(g) } else { all.append(g) }
            }
            open = still
            let vj = prints[p.uuid]!
            var best = -1; var bestMean: Float = -1
            for (gi, g) in open.enumerated() where g.count < maxGroup {
                var sum: Float = 0, mx: Float = -1
                for i in g { let s = dot(prints[ps[i].uuid]!, vj); sum += s; mx = max(mx, s) }
                let mean = sum / Float(g.count)
                if mean >= t && mx >= t - 0.10 && mean > bestMean { best = gi; bestMean = mean }
            }
            if best >= 0 { open[best].append(j) } else { open.append([j]) }
        }
        all.append(contentsOf: open)
        return all.filter { $0.count >= 2 }.map { idx in
            let u = idx.map { ps[$0].uuid }
            return DupGroup(id: String(u[0].prefix(8)), uuids: u, start: ps[idx[0]].date)
        }.sorted { $0.start > $1.start }
    }

    /// Split a group into "same shot" clusters (pairs at or above 0.85 are repeats of each other).
    static func subclusters(_ uuids: [String], prints: Fingerprints, threshold: Float = 0.85) -> [[String]] {
        var parent = Array(0..<uuids.count)
        func find(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        for i in 0..<uuids.count { for j in (i + 1)..<max(i + 1, uuids.count) {
            if let a = prints.get(uuids[i]), let b = prints.get(uuids[j]), dot(a, b) >= threshold { parent[find(j)] = find(i) }
        } }
        var buckets: [Int: [String]] = [:]
        for i in 0..<uuids.count { buckets[find(i), default: []].append(uuids[i]) }
        return buckets.keys.sorted().map { buckets[$0]! }
    }
}

// MARK: - Free score (no AI): edited 45, in one of your albums 40, favourite 30, sharpness 20, resolution 5

enum FreeScore {
    static func sharpness(_ cg: CGImage) -> Double? {
        let w = cg.width, h = cg.height
        guard w > 3, h > 3 else { return nil }
        var px = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = 0.0, sq = 0.0; var n = 0.0
        for y in 1..<(h - 1) {
            let r = y * w
            for x in 1..<(w - 1) {
                let c = Double(px[r + x])
                let l = Double(px[r + x - w]) + Double(px[r + x + w]) + Double(px[r + x - 1]) + Double(px[r + x + 1]) - 4 * c
                sum += l; sq += l * l; n += 1
            }
        }
        let mean = sum / n
        return sq / n - mean * mean
    }

    /// Scale to 0...1 inside the group; differences smaller than `minRange` count as a tie (0.5).
    static func rank01(_ v: [Double?], minRange: Double, relative: Bool) -> [Double] {
        let known = v.compactMap { $0 }
        guard known.count >= 2, let lo = known.min(), let hi = known.max() else { return v.map { _ in 0.5 } }
        let limit = relative ? minRange * max(abs(hi), 1e-9) : minRange
        if hi - lo <= limit { return v.map { _ in 0.5 } }
        return v.map { $0 == nil ? 0.5 : ($0! - lo) / (hi - lo) }
    }

    /// Blocking: loads small copies of each photo to measure sharpness.
    static func pick(_ g: DupGroup, info: [String: PhotoInfo]) -> Pick {
        let items = g.uuids.map { info[$0] }
        let assets = PhotoLibrary.shared.assets(g.uuids)
        let sharpRaw: [Double?] = g.uuids.enumerated().map { i, u in
            guard let a = assets[u] else { return nil }
            // Edited photos can be cropped, so measure the original, like for like.
            let cg = PhotoLibrary.shared.cgImage(a, side: 512, original: items[i]?.edited ?? false)
                ?? PhotoLibrary.shared.cgImage(a, side: 512, network: true)
            return cg.flatMap(sharpness)
        }
        let sharp = rank01(sharpRaw, minRange: 0.15, relative: true)
        let res = rank01(items.map { Double(($0?.width ?? 0) * ($0?.height ?? 0)) }, minRange: 1e-9, relative: false)
        let allEdited = items.allSatisfy { $0?.edited ?? false }, allFav = items.allSatisfy { $0?.favorite ?? false }
        let allAlbum = items.allSatisfy { !($0?.albums.isEmpty ?? true) }
        var scores: [Double] = []
        for i in 0..<g.size {
            let it = items[i]
            var s = 20 * sharp[i] + 5 * res[i]
            if it?.edited == true && !allEdited { s += 45 }
            if it?.favorite == true && !allFav { s += 30 }
            if !(it?.albums.isEmpty ?? true) && !allAlbum { s += 40 }
            scores.append(s)
        }
        var top = 0
        for i in 1..<scores.count where scores[i] > scores[top] { top = i }
        var keep = [g.uuids[top]]
        let clusters = Grouper.subclusters(g.uuids, prints: Fingerprints.shared)
        if clusters.count > 1 {
            for cl in clusters {
                let b = cl.max { scores[g.uuids.firstIndex(of: $0)!] < scores[g.uuids.firstIndex(of: $1)!] }!
                if !keep.contains(b) { keep.append(b) }
            }
        }
        let sharpest = sharpRaw.enumerated().compactMap { $0.element == nil ? nil : ($0.offset, $0.element!) }.max { $0.1 < $1.1 }?.0
        var reasons: [String: String] = [:]
        for (i, u) in g.uuids.enumerated() {
            var why: [String] = []
            if items[i]?.favorite == true && !allFav { why.append("you hearted it") }
            if items[i]?.edited == true && !allEdited { why.append("you edited it") }
            if let al = items[i]?.albums, !al.isEmpty, !allAlbum { why.append("it's in your “\(al[0])” album") }
            if i == sharpest && sharp[i] > 0.5 { why.append("it's the sharpest") }
            if u == g.uuids[top] {
                reasons[u] = "Best guess: " + (why.isEmpty ? "it scored highest on sharpness and size." : why.joined(separator: ", ") + ".")
            } else if keep.contains(u) {
                reasons[u] = "Looks like a different shot from the best one, so it's kept too."
            } else {
                reasons[u] = "Very similar to photo \(top + 1), which looks " + (sharp[i] < sharp[top] ? "sharper." : "a little better overall.")
            }
        }
        return Pick(best: g.uuids[top], keep: keep, reasons: reasons,
                    summary: "Best guess from sharpness, albums, hearts and edits (no AI). Turn on AI in Settings for better picks.",
                    byAI: false, model: nil, time: Date().timeIntervalSince1970)
    }
}

// MARK: - AI picker (same prompt and answer format as the web app)

enum AI {
    static let base = "You are the users photo editor assistant going through a set of similar shots taken together. Judge only what you can see: image sharpness, focus on the subject, exposure, composition, expressions (eyes open, natural, engaged), timing. Pay close attention to genuine, natural, or attractive facial expressions to find the most pleasing image(s). After that, look for artistic or pleasing composition, colors, etc. Weigh artistic composition and mood above technical exposure: a darker, moodier frame or a background blur could make the better picture, so only mark exposure down when it actually hides the subject or loses detail. Tighter framing with fewer subjects is not a flaw. Judge whether the crop makes a cleaner, better framed picture with proper focus on the subject(s), not how much is in the frame.\n\nScore every image 0-100 and name the single strongest one as `best`.\n\n"
    static let keepText: [String: String] = [
        "fewer": "`keep` is the list of images to hold on to. Keep only the single best image, unless another one is a clearly different picture - different people in frame, a different pose or a different scene. Repeats of the same moment go, even when they are good. Say in each reason why it earned its place or why it did not.",
        "balanced": "`keep` is the list of images a good editor would hold on to. Often that is just the best one, but not always: keep more than one when the set contains genuinely distinct pictures - a different pose, a different composition or framing, different people in frame, a different moment - or when two or three are all excellent and each offers something the others do not. Do not keep near-identical repeats where one is simply better than the other. There is no target number; keep exactly as many as deserve it, and say in each reason why it earned its place or why it did not.",
        "more": "`keep` is the list of images to hold on to. The owner likes to keep good photos: keep every image that is a good photo in its own right and offers something the others do not - a different expression, pose, framing or moment. Only leave out clear repeats that are worse in every way, such as a blink, motion blur, an awkward moment or an obviously weaker near-copy. Say in each reason why it earned its place or why it did not.",
    ]
    static func system(_ style: String) -> String { base + (keepText[style] ?? keepText["balanced"]!) }

    static func schema(strictExtras: Bool = true) -> [String: Any] {
        func obj(_ props: [String: Any], _ req: [String]) -> [String: Any] {
            var o: [String: Any] = ["type": "object", "properties": props, "required": req]
            if strictExtras { o["additionalProperties"] = false }
            return o
        }
        let item = obj([
            "image": ["type": "integer", "description": "1-based image number"],
            "score": ["type": "number", "minimum": 0, "maximum": 100, "description": "0-100 overall keep-worthiness"],
            "sharpness": ["type": "number", "minimum": 0, "maximum": 10, "description": "0-10, 10 = tack sharp"],
            "composition": ["type": "number", "minimum": 0, "maximum": 10, "description": "0-10"],
            "expression_or_moment": ["type": "number", "minimum": 0, "maximum": 10, "description": "0-10; eyes open, good timing, no blink"],
            "reason": ["type": "string"],
        ], ["image", "score", "sharpness", "composition", "expression_or_moment", "reason"])
        return obj([
            "ranking": ["type": "array", "items": item],
            "best": ["type": "integer"],
            "keep": ["type": "array", "items": ["type": "integer"], "description": "image numbers worth keeping: the best, plus any that are a genuinely different shot (different framing, people, moment) or equally good"],
            "confidence": ["type": "number", "minimum": 0, "maximum": 1, "description": "0-1"],
            "summary": ["type": "string"],
        ], ["ranking", "best", "keep", "confidence", "summary"])
    }

    /// Dollars per million tokens (input, output). Unknown models are priced like a mid-tier one.
    static let prices: [String: (Double, Double)] = [
        "gpt-6.1-sol": (2, 10), "gpt-6-sol": (2, 10), "gpt-6-luna": (0.1, 0.5), "gpt-6-astra": (10, 50),
        "gpt-5.6-luna": (0.2, 1.2), "gpt-5.6-terra": (2, 12), "gpt-5.6-sol": (4, 20),
        "claude-haiku-5-5": (0.1, 0.5), "claude-sonnet-5-5": (2, 10), "claude-opus-5-5": (4, 20), "claude-fable-5-1": (10, 50),
        "gemini-3.8-flash": (0.75, 3.75), "gemini-4-argon": (2, 10), "accounts/fireworks/models/qwen3p8-max": (2, 6),
    ]
    static func cost(_ model: String, _ inTok: Int, _ outTok: Int) -> Double {
        let p = prices[model] ?? (2, 10)
        return (Double(inTok) * p.0 + Double(outTok) * p.1) / 1e6
    }

    struct Failure: Error, LocalizedError { let msg: String; var errorDescription: String? { msg } }

    static func jpeg(_ cg: CGImage) -> String? {
        let rep = NSBitmapImageRep(cgImage: cg)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8])?.base64EncodedString()
    }

    static func userText(_ items: [PhotoInfo?], sizes: [Int64]) -> String {
        var lines = ["Photos in this set:"]
        for (i, it) in items.enumerated() {
            var l = "Image \(i + 1): \(it?.width ?? 0)x\(it?.height ?? 0) pixels, \(String(format: "%.1f", Double(sizes[i]) / 1e6)) MB"
            if it?.edited == true { l += ", user chose to edit this photo" }
            if let al = it?.albums, !al.isEmpty { l += ", user put this photo in their album" + (al.count > 1 ? "s " : " ") + al.map { "\"\($0)\"" }.joined(separator: ", ") }
            lines.append(l)
        }
        if items.contains(where: { !($0?.albums.isEmpty ?? true) }) && !items.allSatisfy({ !($0?.albums.isEmpty ?? true) }) {
            lines.append("The user added some of these photos to albums themselves, a strong sign they chose those. Keep any photo that is in an album unless it is clearly worse than the others, and prefer it as `best` when it is close.")
        }
        lines.append("Return JSON per the schema. Scores: score 0-100, sharpness/composition/expression_or_moment 0-10. Write in English.")
        return lines.joined(separator: "\n")
    }

    /// Blocking network call. Returns the pick and its cost in dollars.
    static func pick(_ g: DupGroup, info: [String: PhotoInfo], settings s: Settings) throws -> (Pick, Double) {
        let provider = s.provider, model = s.model(provider), key = s.key(provider)
        let assets = PhotoLibrary.shared.assets(g.uuids)
        var imgs: [String] = []
        for u in g.uuids {
            guard let a = assets[u], let cg = PhotoLibrary.shared.cgImage(a, side: 1024, network: true), let b = jpeg(cg) else {
                throw Failure(msg: "Couldn't load every photo in this group")
            }
            imgs.append(b)
        }
        let sizes = g.uuids.map { assets[$0].map(PhotoLibrary.shared.fileSize) ?? 0 }
        let text = userText(g.uuids.map { info[$0] }, sizes: sizes)
        let sys = system(s.keepStyle)
        var req: URLRequest
        var body: [String: Any]
        switch provider {
        case .openai:
            var content: [[String: Any]] = [["type": "input_text", "text": sys]]
            for (i, b) in imgs.enumerated() {
                content.append(["type": "input_text", "text": "Image \(i + 1):"])
                content.append(["type": "input_image", "image_url": "data:image/jpeg;base64,\(b)"])
            }
            content.append(["type": "input_text", "text": text])
            body = ["model": model, "input": [["role": "user", "content": content]],
                    "text": ["format": ["type": "json_schema", "name": "ranking", "schema": schema(), "strict": true]]]
            req = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .anthropic:
            var content: [[String: Any]] = []
            for (i, b) in imgs.enumerated() {
                content.append(["type": "text", "text": "Image \(i + 1):"])
                content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": b]])
            }
            content.append(["type": "text", "text": text])
            body = ["model": model, "max_tokens": 4000, "system": sys, "messages": [["role": "user", "content": content]],
                    "output_config": ["format": ["type": "json_schema", "schema": schema()], "effort": "low"]]
            req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            req.setValue(key, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .gemini:
            var parts: [[String: Any]] = [["text": sys]]
            for (i, b) in imgs.enumerated() {
                parts.append(["text": "Image \(i + 1):"])
                parts.append(["inline_data": ["mime_type": "image/jpeg", "data": b]])
            }
            parts.append(["text": text])
            body = ["contents": [["role": "user", "parts": parts]],
                    "generationConfig": ["responseMimeType": "application/json", "responseSchema": schema(strictExtras: false), "temperature": 1.0]]
            req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!)
            req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        case .fireworks:
            var content: [[String: Any]] = []
            for (i, b) in imgs.enumerated() {
                content.append(["type": "text", "text": "Image \(i + 1):"])
                content.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(b)"]])
            }
            content.append(["type": "text", "text": text])
            body = ["model": model, "max_tokens": 4000, "temperature": 1.0, "reasoning_effort": "none",
                    "messages": [["role": "system", "content": sys], ["role": "user", "content": content]],
                    "response_format": ["type": "json_object", "schema": schema()]]
            req = URLRequest(url: URL(string: "https://api.fireworks.ai/inference/v1/chat/completions")!)
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .none:
            throw Failure(msg: "AI is off")
        }
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 240
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, status) = try syncRequest(req)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure(msg: "The AI sent back something unreadable") }
        if status >= 300 {
            let msg = ((json["error"] as? [String: Any])?["message"] as? String) ?? "error \(status)"
            throw Failure(msg: msg)
        }
        var txt = ""; var inTok = 0, outTok = 0
        switch provider {
        case .openai:
            txt = json["output_text"] as? String ?? ""
            if txt.isEmpty {
                for item in json["output"] as? [[String: Any]] ?? [] {
                    for c in item["content"] as? [[String: Any]] ?? [] where c["type"] as? String == "output_text" { txt = c["text"] as? String ?? "" }
                }
            }
            let u = json["usage"] as? [String: Any]; inTok = u?["input_tokens"] as? Int ?? 0; outTok = u?["output_tokens"] as? Int ?? 0
        case .anthropic:
            if json["stop_reason"] as? String == "refusal" { throw Failure(msg: "The model declined to look at these photos") }
            txt = (json["content"] as? [[String: Any]] ?? []).first { $0["type"] as? String == "text" }?["text"] as? String ?? ""
            let u = json["usage"] as? [String: Any]; inTok = u?["input_tokens"] as? Int ?? 0; outTok = u?["output_tokens"] as? Int ?? 0
        case .gemini:
            let parts = (((json["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
            txt = parts.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
            let u = json["usageMetadata"] as? [String: Any]
            inTok = u?["promptTokenCount"] as? Int ?? 0; outTok = (u?["candidatesTokenCount"] as? Int ?? 0) + (u?["thoughtsTokenCount"] as? Int ?? 0)
        case .fireworks:
            txt = (((json["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String) ?? ""
            if let r = txt.range(of: "</think>") { txt = String(txt[r.upperBound...]) }
            let u = json["usage"] as? [String: Any]; inTok = u?["prompt_tokens"] as? Int ?? 0; outTok = u?["completion_tokens"] as? Int ?? 0
        case .none: break
        }
        if let a = txt.firstIndex(of: "{"), let b = txt.lastIndex(of: "}") { txt = String(txt[a...b]) }
        guard let ans = try? JSONSerialization.jsonObject(with: Data(txt.utf8)) as? [String: Any] else { throw Failure(msg: "The AI's answer couldn't be read") }
        let dollars = cost(model, inTok, outTok)

        // Match each reason to its photo ONLY by the number the model wrote next to it.
        var byIndex: [Int: [String: Any]] = [:]
        for r in ans["ranking"] as? [[String: Any]] ?? [] {
            if let n = (r["image"] as? NSNumber)?.intValue, n >= 1, n <= g.size, byIndex[n] == nil { byIndex[n] = r }
        }
        guard !byIndex.isEmpty else { throw Failure(msg: "The AI gave no usable photo numbers") }
        let topIdx = byIndex.max { (($0.value["score"] as? NSNumber)?.doubleValue ?? -1) < (($1.value["score"] as? NSNumber)?.doubleValue ?? -1) }!.key
        let top = g.uuids[topIdx - 1]
        var keep = ((ans["keep"] as? [Any]) ?? []).compactMap { ($0 as? NSNumber)?.intValue }.filter { $0 >= 1 && $0 <= g.size }.map { g.uuids[$0 - 1] }
        if !keep.contains(top) { keep.insert(top, at: 0) }
        var seen = Set<String>(); keep = keep.filter { seen.insert($0).inserted }
        var reasons: [String: String] = [:]
        for (n, r) in byIndex { reasons[g.uuids[n - 1]] = r["reason"] as? String ?? "" }
        let p = Pick(best: top, keep: keep, reasons: reasons, summary: ans["summary"] as? String ?? "",
                     byAI: true, model: model, time: Date().timeIntervalSince1970)
        return (p, dollars)
    }

    static func syncRequest(_ req: URLRequest) throws -> (Data, Int) {
        let sem = DispatchSemaphore(value: 0)
        var out: (Data, Int)?; var err: Error?
        URLSession.shared.dataTask(with: req) { d, r, e in
            if let e { err = e } else { out = (d ?? Data(), (r as? HTTPURLResponse)?.statusCode ?? 0) }
            sem.signal()
        }.resume()
        sem.wait()
        if let err { throw Failure(msg: err.localizedDescription) }
        return out!
    }
}

func pickKey(_ uuids: [String]) -> String {
    let d = Insecure.SHA1.hash(data: Data(uuids.sorted().joined(separator: "|").utf8))
    return d.map { String(format: "%02x", $0) }.joined()
}
