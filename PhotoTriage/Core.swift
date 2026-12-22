// Core types, settings, key storage, files on disk, and access to the Photos library.
import Foundation
import AppKit
import Photos
import Security
import Observation

// MARK: - Data

struct PhotoInfo: Hashable {
    let uuid: String
    let date: Date
    let width: Int
    let height: Int
    let favorite: Bool
    let edited: Bool
    var albums: [String] = []     // the user's own albums this photo is in
    var aspect: CGFloat { height > 0 ? CGFloat(width) / CGFloat(height) : 1 }
}

struct DupGroup: Identifiable, Hashable {
    let id: String
    let uuids: [String]
    let start: Date
    let key: String           // identifies this exact set of photos (where its AI pick is stored)
    init(id: String, uuids: [String], start: Date) { self.id = id; self.uuids = uuids; self.start = start; key = pickKey(uuids) }
    var size: Int { uuids.count }
}

/// A suggestion for one group: which photo is best and which to keep. Made by the AI, or by the free score.
struct Pick: Codable, Hashable {
    var best: String
    var keep: [String]
    var reasons: [String: String]
    var summary: String
    var byAI: Bool
    var model: String?
    var time: Double
}

/// What the person approved for one group. Same shape as the web app's decisions.json, so it can be imported.
struct Decision: Codable {
    var keep: [String] = []
    var rejected: [String] = []
    var time: Double = 0
    var deleted: [String] = []
    var added: [String: [String]] = [:]

    init(keep: [String], rejected: [String], time: Double) { self.keep = keep; self.rejected = rejected; self.time = time }
    enum K: String, CodingKey { case keep, rejected, time, deleted, added, best }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        keep = (try? c.decode([String].self, forKey: .keep)) ?? []
        if keep.isEmpty, let b = try? c.decode(String.self, forKey: .best) { keep = [b] }
        rejected = (try? c.decode([String].self, forKey: .rejected)) ?? []
        time = (try? c.decode(Double.self, forKey: .time)) ?? 0
        deleted = (try? c.decode([String].self, forKey: .deleted)) ?? []
        added = (try? c.decode([String: [String]].self, forKey: .added)) ?? [:]
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(keep, forKey: .keep); try c.encode(rejected, forKey: .rejected); try c.encode(time, forKey: .time)
        try c.encode(deleted, forKey: .deleted); try c.encode(added, forKey: .added)
    }
}

struct VideoDecision: Codable {
    var action: String          // "save" or "archive"
    var time: Double = 0
    var deleted: Bool = false
    var added: [String] = []
    init(action: String, time: Double) { self.action = action; self.time = time }
    enum K: String, CodingKey { case action, time, deleted, added }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        action = (try? c.decode(String.self, forKey: .action)) ?? "save"
        time = (try? c.decode(Double.self, forKey: .time)) ?? 0
        deleted = (try? c.decode(Bool.self, forKey: .deleted)) ?? false
        added = (try? c.decode([String].self, forKey: .added)) ?? []
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(action, forKey: .action); try c.encode(time, forKey: .time); try c.encode(deleted, forKey: .deleted); try c.encode(added, forKey: .added)
    }
}

struct MonthSpend: Codable { var dollars: Double = 0; var calls: Int = 0 }

// MARK: - Settings

enum Provider: String, CaseIterable, Identifiable {
    case none, openai, anthropic, gemini, fireworks
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "No AI (free)"
        case .openai: return "OpenAI"
        case .anthropic: return "Anthropic (Claude)"
        case .gemini: return "Google Gemini"
        case .fireworks: return "Fireworks (Qwen)"
        }
    }
    var models: [(String, String)] {
        switch self {
        case .none: return []
        case .openai: return [("gpt-6.1-sol", "Best match to your own choices in testing (recommended)"), ("gpt-6-sol", "Keeps the most"), ("gpt-6-luna", "Cheapest")]
        case .anthropic: return [("claude-sonnet-5-5", "Balanced (recommended)"), ("claude-haiku-5-5", "Fastest, cheapest"), ("claude-opus-5-5", "Strongest, slower")]
        case .gemini: return [("gemini-3.8-flash", "Fast and strong (recommended)"), ("gemini-4-argon", "Stronger, slower")]
        case .fireworks: return [("accounts/fireworks/models/qwen3p8-max", "Qwen 3.8 Max")]
        }
    }
    var keyURL: URL? {
        switch self {
        case .openai: return URL(string: "https://platform.openai.com/api-keys")
        case .anthropic: return URL(string: "https://console.anthropic.com/settings/keys")
        case .gemini: return URL(string: "https://aistudio.google.com/apikey")
        case .fireworks: return URL(string: "https://fireworks.ai/account/api-keys")
        case .none: return nil
        }
    }
}

@Observable final class Settings {
    static let shared = Settings()
    @ObservationIgnored private let d = UserDefaults.standard

    var provider: Provider { didSet { d.set(provider.rawValue, forKey: "provider") } }
    var models: [String: String] { didSet { d.set(models, forKey: "models") } }
    var keepStyle: String { didSet { d.set(keepStyle, forKey: "keepStyle") } }          // fewer | balanced | more
    var monthlyLimit: Double { didSet { d.set(monthlyLimit, forKey: "monthlyLimit") } }  // dollars, 0 = no limit
    var autoScore: Bool { didSet { d.set(autoScore, forKey: "autoScore") } }
    var similarity: Double { didSet { d.set(similarity, forKey: "similarity") } }
    var windowSeconds: Double { didSet { d.set(windowSeconds, forKey: "windowSeconds") } }
    var addKeywords: Bool { didSet { d.set(addKeywords, forKey: "addKeywords") } }
    var onboarded: Bool { didSet { d.set(onboarded, forKey: "onboarded") } }
    private(set) var keys: [String: String] = [:]

    init() {
        provider = Provider(rawValue: d.string(forKey: "provider") ?? "") ?? .none
        models = (d.dictionary(forKey: "models") as? [String: String]) ?? [:]
        keepStyle = d.string(forKey: "keepStyle") ?? "balanced"
        monthlyLimit = d.object(forKey: "monthlyLimit") as? Double ?? 20
        autoScore = d.object(forKey: "autoScore") as? Bool ?? true
        similarity = d.object(forKey: "similarity") as? Double ?? 0.80
        windowSeconds = d.object(forKey: "windowSeconds") as? Double ?? 300
        addKeywords = d.object(forKey: "addKeywords") as? Bool ?? false
        onboarded = d.bool(forKey: "onboarded")
        for p in Provider.allCases where p != .none { if let k = Keychain.get(p.rawValue) { keys[p.rawValue] = k } }
    }

    func model(_ p: Provider) -> String { models[p.rawValue] ?? p.models.first?.0 ?? "" }
    func setModel(_ p: Provider, _ m: String) { models[p.rawValue] = m }
    func key(_ p: Provider) -> String { keys[p.rawValue] ?? "" }
    func setKey(_ p: Provider, _ k: String) {
        let k = k.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.isEmpty { Keychain.delete(p.rawValue); keys[p.rawValue] = nil } else { Keychain.set(p.rawValue, k); keys[p.rawValue] = k }
    }
    var aiReady: Bool { provider != .none && !key(provider).isEmpty }
}

// MARK: - Keychain (API keys never go in plain files)

enum Keychain {
    static let service = "love.riddle.phototriage.apikeys"
    static func get(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ account: String, _ value: String) {
        delete(account)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecValueData as String: Data(value.utf8)]
        SecItemAdd(q as CFDictionary, nil)
    }
    static func delete(_ account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}

// MARK: - Files on disk (~/Library/Application Support/Photo Triage)

enum Store {
    static let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Photo Triage", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()
    static func url(_ name: String) -> URL { dir.appendingPathComponent(name) }
    static func load<T: Decodable>(_ name: String, as: T.Type) -> T? {
        guard let data = try? Data(contentsOf: url(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
    static func save<T: Encodable>(_ value: T, _ name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url(name), options: .atomic)
    }
}

// MARK: - Photos library

enum Lib {
    static func localID(_ uuid: String) -> String { uuid.contains("/") ? uuid : uuid + "/L0/001" }
    static func uuid(_ a: PHAsset) -> String { String(a.localIdentifier.split(separator: "/").first ?? "") }
}

final class PhotoLibrary: NSObject, PHPhotoLibraryChangeObserver {
    static let shared = PhotoLibrary()
    let manager = PHCachingImageManager()
    var onChange: (() -> Void)?
    private var observing = false
    private let lock = NSLock()
    private var byUUID: [String: PHAsset] = [:]
    private var sizes: [String: Int64] = [:]

    var status: PHAuthorizationStatus { PHPhotoLibrary.authorizationStatus(for: .readWrite) }

    func requestAccess() async -> PHAuthorizationStatus {
        await withCheckedContinuation { c in PHPhotoLibrary.requestAuthorization(for: .readWrite) { c.resume(returning: $0) } }
    }
    func startObserving() {
        if observing { return }
        PHPhotoLibrary.shared().register(self); observing = true
    }
    func photoLibraryDidChange(_ changeInstance: PHChange) { DispatchQueue.main.async { self.onChange?() } }

    private func fetch(_ type: PHAssetMediaType) -> [PHAsset] {
        let o = PHFetchOptions()
        o.predicate = NSPredicate(format: "mediaType == %d", type.rawValue)
        o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let r = PHAsset.fetchAssets(with: o)
        var out = [PHAsset](); out.reserveCapacity(r.count)
        r.enumerateObjects { a, _, _ in out.append(a) }
        lock.lock(); for a in out { byUUID[Lib.uuid(a)] = a }; lock.unlock()
        return out
    }
    func fetchPhotos() -> [PHAsset] { fetch(.image) }

    /// Which of the user's own albums each photo is in (album names by photo id). Shared albums hold separate copies, so they're left out.
    func albumMap() -> [String: [String]] {
        var out: [String: [String]] = [:]
        let o = PHFetchOptions(); o.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil).enumerateObjects { c, _, _ in
            let t = (c.localizedTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, !t.hasPrefix("Photo Triage") else { return }
            PHAsset.fetchAssets(in: c, options: o).enumerateObjects { a, _, _ in
                let u = Lib.uuid(a)
                if !(out[u]?.contains(t) ?? false) { out[u, default: []].append(t) }
            }
        }
        return out
    }
    func fetchVideos() -> [PHAsset] { fetch(.video) }

    func asset(_ uuid: String) -> PHAsset? {
        lock.lock(); let a = byUUID[uuid]; lock.unlock()
        if let a { return a }
        return assets([uuid])[uuid]
    }
    /// Only items still in the library (not deleted) come back.
    func assets(_ uuids: [String]) -> [String: PHAsset] {
        guard !uuids.isEmpty else { return [:] }
        var out: [String: PHAsset] = [:]
        PHAsset.fetchAssets(withLocalIdentifiers: uuids.map(Lib.localID), options: nil).enumerateObjects { a, _, _ in out[Lib.uuid(a)] = a }
        lock.lock(); for (k, v) in out { byUUID[k] = v }; lock.unlock()
        return out
    }

    /// Size of the original file, in bytes.
    func fileSize(_ a: PHAsset) -> Int64 {
        let u = Lib.uuid(a)
        lock.lock(); if let s = sizes[u] { lock.unlock(); return s }; lock.unlock()
        let res = PHAssetResource.assetResources(for: a)
        let main = res.first { $0.type == .photo || $0.type == .video } ?? res.first
        let s = (main?.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
        lock.lock(); sizes[u] = s; lock.unlock()
        return s
    }

    /// Blocking image request, for background work only.
    func cgImage(_ a: PHAsset, side: CGFloat, original: Bool = false, network: Bool = false) -> CGImage? {
        cgImageWithInfo(a, side: side, original: original, network: network).0
    }
    func cgImageWithInfo(_ a: PHAsset, side: CGFloat, original: Bool = false, network: Bool = false) -> (CGImage?, String) {
        let o = PHImageRequestOptions()
        o.isSynchronous = true; o.deliveryMode = .highQualityFormat; o.resizeMode = .fast; o.isNetworkAccessAllowed = network
        if original { o.version = .original }
        var out: CGImage?; var why = ""
        manager.requestImage(for: a, targetSize: CGSize(width: side, height: side), contentMode: .aspectFit, options: o) { img, info in
            out = img?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            if out == nil {
                let err = info?[PHImageErrorKey] as? NSError
                why = "inCloud=\(info?[PHImageResultIsInCloudKey] ?? "?") cancelled=\(info?[PHImageCancelledKey] ?? "?") degraded=\(info?[PHImageResultIsDegradedKey] ?? "?") error=\(err.map { "\($0.domain) \($0.code) \($0.localizedDescription)" } ?? "none") img=\(img == nil ? "nil" : "noCG")"
            }
        }
        return (out, why)
    }

    func image(_ a: PHAsset, side: CGFloat) async -> NSImage? {
        await withCheckedContinuation { c in
            let o = PHImageRequestOptions()
            o.deliveryMode = .highQualityFormat; o.resizeMode = .fast; o.isNetworkAccessAllowed = true
            manager.requestImage(for: a, targetSize: CGSize(width: side, height: side), contentMode: .aspectFit, options: o) { img, _ in
                c.resume(returning: img)
            }
        }
    }

    func playerItem(_ a: PHAsset) async -> AVPlayerItemBox? {
        await withCheckedContinuation { c in
            let o = PHVideoRequestOptions(); o.isNetworkAccessAllowed = true; o.deliveryMode = .automatic
            manager.requestPlayerItem(forVideo: a, options: o) { item, _ in c.resume(returning: item.map(AVPlayerItemBox.init)) }
        }
    }

    /// Moves items to Recently Deleted. macOS shows its own "Delete N photos?" confirmation.
    func delete(_ uuids: [String]) async -> (ok: Bool, cancelled: Bool, gone: [String], error: String?) {
        let found = Array(assets(uuids).values)
        if found.isEmpty { return (true, false, [], nil) }
        return await withCheckedContinuation { c in
            PHPhotoLibrary.shared().performChanges({ PHAssetChangeRequest.deleteAssets(found as NSArray) }) { ok, err in
                let cancelled = (err as NSError?)?.code == 3072
                c.resume(returning: (ok, cancelled, ok ? found.map(Lib.uuid) : [], err?.localizedDescription))
            }
        }
    }
}

import AVFoundation
final class AVPlayerItemBox: @unchecked Sendable { let item: AVPlayerItem; init(_ i: AVPlayerItem) { item = i } }

// MARK: - Image cache for the screen

@MainActor final class ImageCache {
    static let shared = ImageCache()
    private let cache = NSCache<NSString, NSImage>()
    init() { cache.countLimit = 600 }
    func cached(_ uuid: String, _ side: CGFloat) -> NSImage? { cache.object(forKey: "\(uuid)@\(Int(side))" as NSString) }
    func image(_ uuid: String, side: CGFloat) async -> NSImage? {
        let k = "\(uuid)@\(Int(side))" as NSString
        if let i = cache.object(forKey: k) { return i }
        guard let a = PhotoLibrary.shared.asset(uuid) else { return nil }
        let img = await PhotoLibrary.shared.image(a, side: side)
        if let img { cache.setObject(img, forKey: k) }
        return img
    }
}

// MARK: - Tags and "Show in Photos" (AppleScript; only used if the person asks for it)

enum PhotosScript {
    private static func esc(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }

    @discardableResult
    static func run(_ script: String) -> String? {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript"); p.arguments = ["-"]
        let inPipe = Pipe(), outPipe = Pipe(); p.standardInput = inPipe; p.standardOutput = outPipe; p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        inPipe.fileHandleForWriting.write(Data(script.utf8)); try? inPipe.fileHandleForWriting.close()
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(data: out, encoding: .utf8) : nil
    }

    /// Asks macOS (once) whether Photo Triage may control Photos. True if allowed.
    static func canControlPhotos() -> Bool { run("tell application \"Photos\" to get name") != nil }

    static func reveal(_ uuid: String) {
        DispatchQueue.global().async { run("tell application \"Photos\"\n activate\n spotlight media item id \"\(esc(uuid))\"\nend tell") }
    }

    /// Adds keywords. Returns {uuid: keywords actually added} so undo removes only what we added.
    static func addKeywords(_ assignments: [String: [String]]) -> [String: [String]] {
        var lines = ["set out to \"\"", "tell application \"Photos\""]
        for (uuid, kws) in assignments {
            let list = kws.map { "\"\(esc($0))\"" }.joined(separator: ", ")
            lines.append("""
              try
                set mi to media item id "\(esc(uuid))"
                set kw to keywords of mi
                if kw is missing value then set kw to {}
                set added to ""
                repeat with k in {\(list)}
                  if kw does not contain (k as string) then
                    set kw to kw & {k as string}
                    set added to added & (k as string) & "|"
                  end if
                end repeat
                set keywords of mi to kw
                set out to out & "OK \(esc(uuid)) " & added & linefeed
              end try
            """)
        }
        lines.append("end tell"); lines.append("return out")
        var res: [String: [String]] = [:]
        for ln in (run(lines.joined(separator: "\n")) ?? "").split(separator: "\n") where ln.hasPrefix("OK ") {
            let parts = ln.dropFirst(3).split(separator: " ", maxSplits: 1)
            guard let u = parts.first else { continue }
            res[String(u)] = parts.count > 1 ? parts[1].split(separator: "|").map(String.init) : []
        }
        return res
    }

    static func removeKeywords(_ assignments: [String: [String]]) {
        var lines = ["tell application \"Photos\""]
        for (uuid, kws) in assignments where !kws.isEmpty {
            let list = kws.map { "\"\(esc($0))\"" }.joined(separator: ", ")
            lines.append("""
              try
                set mi to media item id "\(esc(uuid))"
                set kw to keywords of mi
                if kw is missing value then set kw to {}
                set newkw to {}
                repeat with k in kw
                  if {\(list)} does not contain (k as string) then set end of newkw to (k as string)
                end repeat
                set keywords of mi to newkw
              end try
            """)
        }
        lines.append("end tell")
        run(lines.joined(separator: "\n"))
    }
}
