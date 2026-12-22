// Everything the screens show, and every action the person can take.
import Foundation
import AppKit
import Photos
import Observation

enum Phase { case loading, welcome, denied, aiSetup, main }
enum ViewKind: String, Hashable { case review, suggested, videos, done }
enum SortKind: String, CaseIterable { case newest = "Newest", oldest = "Oldest", biggest = "Biggest" }

struct VideoItem: Identifiable, Hashable { let id: String; let date: Date; let duration: Double; let size: Int64; let name: String }
struct DoneItem: Identifiable, Hashable { let id: String; let time: Double; let items: [String]; let keep: Set<String>; let deleted: Set<String>; let rejected: Int }
struct ViewerState { var items: [String]; var index: Int; var groupID: String?; var readOnlyKeep: Set<String>? }

enum UndoItem { case group(DupGroup, Int); case video(VideoItem, Int) }

@MainActor @Observable final class AppState {
    static let shared = AppState()
    let settings = Settings.shared

    var phase: Phase = .loading
    var view: ViewKind = .review { didSet { rebuildList(); if view == .done { rebuildDone() } } }
    var sort: SortKind = .newest { didSet { rebuildList() } }

    // library
    var info: [String: PhotoInfo] = [:]
    private var allGroups: [DupGroup] = []
    var list: [DupGroup] = []
    var selID: String? { didSet { if let s = selID, let g = list.first(where: { $0.id == s }) { focus = bestIndex(s); markSeen(g); ensurePick(g, front: true) } } }
    var focus = 0
    var marks: [String: Set<String>] = [:]          // groups the person changed by hand
    var picks: [String: Pick] = [:]
    var sizes: [String: Int64] = [:]               // file size of each photo, filled in as groups appear
    private var sizing: Set<String> = []
    var seenAI: Set<String> = []                   // AI suggestions already looked at (kept across launches)
    var aiFailed: Set<String> = []                 // groups the AI couldn't do; they fall back to the best guess
    var indexing: (done: Int, total: Int)?
    var firstGroupingDone = false

    // history
    var decisions: [String: Decision] = [:]
    var videoDecisions: [String: VideoDecision] = [:]
    var spend: [String: MonthSpend] = [:]
    var undoStack: [UndoItem] = []
    var doneList: [DoneItem] = []
    var doneSel: String?

    // videos
    var videos: [VideoItem] = []
    var videoSel: String?
    var videoAgeDays = 365 { didSet { loadVideos() } }
    var videoSortBySize = true { didSet { loadVideos() } }
    var videoMinMB = 50 { didSet { loadVideos() } }

    // delete list
    var queueIDs: [String] = []
    var queueBytes: Int64 = 0
    var deleting = false

    // ui
    var toast: String?
    var lastAction: String?
    var viewer: ViewerState?
    var aiNote = ""
    var aiBlocked: String?
    var aiBusy: Set<String> = []
    var askingAgain: String?

    // AI queue
    private var pending: [String] = []
    private var running = 0
    private var freeRunning: Set<String> = []
    private var reloadTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    // MARK: start

    func start() {
        decisions = Store.load("decisions.json", as: [String: Decision].self) ?? [:]
        videoDecisions = Store.load("video_decisions.json", as: [String: VideoDecision].self) ?? [:]
        // Free guesses are cheap to redo, so they're always worked out fresh (they then see albums, hearts and edits as they are now).
        picks = (Store.load("picks.json", as: [String: Pick].self) ?? [:]).filter { $0.value.byAI }
        spend = Store.load("spend.json", as: [String: MonthSpend].self) ?? [:]
        seenAI = Set(Store.load("seen.json", as: [String].self) ?? [])
        switch PhotoLibrary.shared.status {
        case .authorized: afterAccess()
        case .notDetermined: phase = .welcome
        default: phase = .denied
        }
        updateAINote()
    }

    func allowPhotos() async {
        let s = await PhotoLibrary.shared.requestAccess()
        if s == .authorized { afterAccess() } else { phase = .denied }
    }
    func recheckAccess() { if PhotoLibrary.shared.status == .authorized { afterAccess() } }
    /// Photos access granted: go straight in if setup is done (or a key is already saved), else offer the optional AI step.
    private func afterAccess() { if settings.onboarded || settings.aiReady { finishOnboarding() } else { phase = .aiSetup } }
    func finishOnboarding() { settings.onboarded = true; enterMain() }

    private func enterMain() {
        phase = .main
        PhotoLibrary.shared.onChange = { [weak self] in self?.libraryChanged() }
        PhotoLibrary.shared.startObserving()
        reload(index: true)
        loadVideos()
        refreshQueue()
    }

    private func libraryChanged() {
        reloadTask?.cancel()
        reloadTask = Task { try? await Task.sleep(nanoseconds: 3_000_000_000); if !Task.isCancelled { reload(index: true); loadVideos(); refreshQueue() } }
    }

    // MARK: library + grouping

    private var indexingNow = false
    func reload(index: Bool) {
        Task.detached(priority: .userInitiated) {
            let assets = PhotoLibrary.shared.fetchPhotos()
            let albums = PhotoLibrary.shared.albumMap()
            var inf: [String: PhotoInfo] = [:]; inf.reserveCapacity(assets.count)
            for a in assets {
                let u = Lib.uuid(a)
                inf[u] = PhotoInfo(uuid: u, date: a.creationDate ?? .distantPast, width: a.pixelWidth, height: a.pixelHeight,
                                   favorite: a.isFavorite, edited: a.hasAdjustments, albums: albums[u] ?? [])
            }
            await MainActor.run { self.info = inf; self.regroup() }
            guard index else { return }
            let go = await MainActor.run { () -> Bool in if self.indexingNow { return false }; self.indexingNow = true; return true }
            guard go else { return }
            Fingerprints.shared.build(assets, progress: { d, t in
                Task { @MainActor in self.indexing = t > 0 && d < t ? (d, t) : nil }
            }, batch: { Task { @MainActor in self.regroup() } })
            await MainActor.run { self.indexingNow = false; self.indexing = nil; self.regroup() }
        }
    }

    var decidedUUIDs: Set<String> {
        var s = Set<String>()
        for d in decisions.values { s.formUnion(d.keep); s.formUnion(d.rejected) }
        return s
    }

    func regroup() {
        let photos = Array(info.values), skip = decidedUUIDs
        let window = settings.windowSeconds, thr = settings.similarity
        Task.detached(priority: .userInitiated) {
            let prints = Fingerprints.shared.snapshot()
            let gs = Grouper.find(photos: photos, prints: prints, skip: skip, window: window, threshold: thr)
            await MainActor.run {
                // keep ids unique and stable
                var used = Set(self.decisions.keys); var out: [DupGroup] = []
                for g in gs { var id = g.id; var n = 2; while used.contains(id) { id = "\(g.id)-\(n)"; n += 1 }; used.insert(id); out.append(DupGroup(id: id, uuids: g.uuids, start: g.start)) }
                self.allGroups = out
                self.dropAlbumBlindPicks()
                self.firstGroupingDone = true
                self.rebuildList()
            }
        }
    }

    /// AI picks made before the AI was told about albums (10 Nov 2026) are asked again, but only where they'd drop
    /// the group's only photo in one of your albums. Only when AI is on, so a pick is never lost without a new one coming.
    private func dropAlbumBlindPicks() {
        guard settings.aiReady else { return }
        var dropped = 0
        for g in allGroups {
            guard let p = picks[g.key], p.byAI, p.time < 1794265200, marks[g.id] == nil else { continue }
            if !albumLoss(g, keep: Set(p.keep)).isEmpty { picks[g.key] = nil; seenAI.remove(g.id); dropped += 1 }
        }
        if dropped > 0 { savePicksSoon() }
    }

    func rebuildList() {
        var gs = allGroups
        if view == .suggested { gs = gs.filter { picks[$0.key]?.byAI == true } }
        switch sort {
        case .newest: gs.sort { $0.start > $1.start }
        case .oldest: gs.sort { $0.start < $1.start }
        case .biggest: gs.sort { $0.size != $1.size ? $0.size > $1.size : $0.start > $1.start }
        }
        list = gs
        if view == .review || view == .suggested {
            if selID == nil || !gs.contains(where: { $0.id == selID }) { selID = gs.first?.id }
        }
    }

    var reviewCount: Int { allGroups.count }
    var suggestedCount: Int { allGroups.filter { picks[$0.key]?.byAI == true }.count }
    var doneCount: Int { decisions.count }

    // MARK: picks and marks

    /// The suggestion to show. With AI on, the free best guess stays hidden while the AI is still choosing,
    /// so nobody mistakes it for the real suggestion. It's used only if the AI is off, failed, or paused.
    func pick(_ g: DupGroup) -> Pick? {
        guard let p = picks[g.key] else { return nil }
        if p.byAI || !settings.aiReady || aiBlocked != nil || aiFailed.contains(g.id) { return p }
        return nil
    }
    /// True while the AI is on and still has to choose for this group, and the person hasn't chosen by hand.
    func waitingForAI(_ g: DupGroup) -> Bool { marks[g.id] == nil && pick(g) == nil && settings.aiReady }
    func markSeen(_ g: DupGroup) {
        guard picks[g.key]?.byAI == true, !seenAI.contains(g.key) else { return }
        seenAI.insert(g.key); Store.save(Array(seenAI), "seen.json")
    }
    func keepOf(_ g: DupGroup) -> Set<String> {
        if let m = marks[g.id] { return m }
        if let p = pick(g) { return Set(p.keep) }
        return Set(g.uuids)
    }
    func albums(_ u: String) -> [String] { info[u]?.albums ?? [] }
    /// Same original file as another photo in the group (same size, same pixels, both edited or both not).
    func isExactCopy(_ g: DupGroup, _ u: String) -> Bool {
        guard let s = sizes[u], s > 0, let i = info[u] else { return false }
        return g.uuids.contains { o in
            guard o != u, sizes[o] == s, let j = info[o] else { return false }
            return j.width == i.width && j.height == i.height && j.edited == i.edited
        }
    }
    /// Photos about to be removed that are in an album none of the kept photos is in: (photo number, those albums).
    func albumLoss(_ g: DupGroup, keep k: Set<String>) -> [(Int, [String])] {
        let kept = Set(g.uuids.filter { k.contains($0) }.flatMap { albums($0) })
        return g.uuids.enumerated().compactMap { i, u in
            if k.contains(u) { return nil }
            let lost = albums(u).filter { !kept.contains($0) }
            return lost.isEmpty ? nil : (i + 1, lost)
        }
    }
    func isMarked(_ g: DupGroup) -> Bool { marks[g.id] != nil || pick(g) != nil }
    var selected: DupGroup? { list.first { $0.id == selID } }
    private func bestIndex(_ id: String) -> Int {
        guard let g = list.first(where: { $0.id == id }), let p = pick(g), let i = g.uuids.firstIndex(of: p.best) else { return 0 }
        return i
    }

    func toggle(_ g: DupGroup, _ u: String) {
        var k = keepOf(g)
        if k.contains(u) { k.remove(u) } else { k.insert(u) }
        marks[g.id] = k
    }
    func markAllRemove(_ g: DupGroup) { marks[g.id] = [] }

    /// Called when a row scrolls into view: make sure it has a suggestion.
    /// Space freed by deleting the photos currently marked ✕ (nil until sizes are known).
    func freed(_ g: DupGroup) -> Int64? {
        let k = keepOf(g); var total: Int64 = 0
        for u in g.uuids where !k.contains(u) { guard let s = sizes[u] else { return nil }; total += s }
        return total
    }

    func ensurePick(_ g: DupGroup, front: Bool = false) {
        if !sizing.contains(g.id) && g.uuids.contains(where: { sizes[$0] == nil }) {
            sizing.insert(g.id)
            let us = g.uuids
            Task.detached(priority: .utility) {
                let assets = PhotoLibrary.shared.assets(us)
                var out: [String: Int64] = [:]
                for (u, a) in assets { out[u] = PhotoLibrary.shared.fileSize(a) }
                await MainActor.run { for (u, s) in out { self.sizes[u] = s } }
            }
        }
        let key = g.key
        let p = picks[key]
        if p == nil && !freeRunning.contains(key) {
            freeRunning.insert(key)
            let inf = info
            Task.detached(priority: .utility) {
                let fp = FreeScore.pick(g, info: inf)
                await MainActor.run { if self.picks[key] == nil { self.picks[key] = fp; self.savePicksSoon() }; self.freeRunning.remove(key) }
            }
        }
        if settings.aiReady && settings.autoScore && p?.byAI != true { enqueueAI(g, front: front) }
    }

    func aiWaiting(_ id: String) -> Bool { pending.contains(id) }
    func enqueueAI(_ g: DupGroup, front: Bool) {
        guard settings.aiReady, aiBlocked == nil else { return }
        if aiBusy.contains(g.id) { return }
        pending.removeAll { $0 == g.id }
        if front { pending.insert(g.id, at: 0) } else { pending.append(g.id) }
        pump()
    }

    private func pump() {
        while running < 3, !pending.isEmpty, aiBlocked == nil {
            let id = pending.removeFirst()
            guard let g = allGroups.first(where: { $0.id == id }) else { continue }
            if pick(g)?.byAI == true && askingAgain != id { continue }
            if limitReached { aiBlocked = "This month's AI limit of $\(Int(settings.monthlyLimit)) is used up. Raise it in Settings."; updateAINote(); break }
            running += 1; aiBusy.insert(id); updateAINote()
            let inf = info, s = settings
            Task.detached(priority: .utility) {
                var result: Result<(Pick, Double), Error> = .failure(AI.Failure(msg: "not run"))
                for attempt in 0..<3 {
                    do { result = .success(try AI.pick(g, info: inf, settings: s)); break }
                    catch { result = .failure(error); if attempt < 2 { Thread.sleep(forTimeInterval: Double(3 * (attempt + 1))) } }
                }
                await MainActor.run {
                    self.running -= 1; self.aiBusy.remove(id)
                    switch result {
                    case .success(let (p, dollars)):
                        self.picks[g.key] = p; self.aiFailed.remove(id)
                        if self.askingAgain == id { self.marks[id] = nil; self.askingAgain = nil }
                        if self.selID == id { self.markSeen(g); self.focus = self.bestIndex(id) }
                        self.addSpend(dollars); self.savePicksSoon()
                        if self.view == .suggested { self.rebuildList() }
                    case .failure(let e):
                        self.aiFailed.insert(id)
                        if self.askingAgain == id || self.selID == id { self.askingAgain = nil; self.showToast("The AI couldn't look at this group, so it shows a best guess. (\(e.localizedDescription.prefix(100)))") }
                    }
                    self.updateAINote(); self.pump()
                }
            }
        }
    }

    func askAgain(_ g: DupGroup) {
        guard settings.aiReady else { return showToast("Add an AI key in Settings first") }
        aiBlocked = nil; askingAgain = g.id; enqueueAI(g, front: true)
    }
    func aiSettingsChanged() { aiBlocked = nil; updateAINote(); if let g = selected { ensurePick(g) } }

    // MARK: spend

    private var month: String { let f = DateFormatter(); f.dateFormat = "yyyy-MM"; return f.string(from: Date()) }
    var spentThisMonth: Double { spend[month]?.dollars ?? 0 }
    var limitReached: Bool { settings.monthlyLimit > 0 && spentThisMonth >= settings.monthlyLimit }
    private func addSpend(_ d: Double) { var m = spend[month] ?? MonthSpend(); m.dollars += d; m.calls += 1; spend[month] = m; Store.save(spend, "spend.json") }
    func updateAINote() {
        if !settings.aiReady { aiNote = "Free mode (no AI)"; return }
        if let b = aiBlocked { aiNote = b; return }
        if !aiBusy.isEmpty || !pending.isEmpty { aiNote = "AI is looking at \(aiBusy.count + pending.count) group\(aiBusy.count + pending.count == 1 ? "" : "s")…"; return }
        aiNote = "AI this month: \(String(format: "$%.2f", spentThisMonth))" + (settings.monthlyLimit > 0 ? " of $\(Int(settings.monthlyLimit))" : "")
    }

    // MARK: approve / undo

    func approve() {
        guard let g = selected, let idx = list.firstIndex(where: { $0.id == g.id }) else { return }
        if waitingForAI(g) { return showToast("One moment, the AI is still choosing. Or tap the circles to choose yourself.") }
        var k = keepOf(g)
        let loss = albumLoss(g, keep: k)
        if !loss.isEmpty {
            switch askAboutAlbums(loss) {
            case .keepToo: for (n, _) in loss { k.insert(g.uuids[n - 1]) }; marks[g.id] = k
            case .removeAnyway: break
            case .cancel: return
            }
        }
        let keep = g.uuids.filter { k.contains($0) }, rej = g.uuids.filter { !k.contains($0) }
        decisions[g.id] = Decision(keep: keep, rejected: rej, time: Date().timeIntervalSince1970)
        saveDecisions()
        if settings.addKeywords {
            var a: [String: [String]] = [:]
            for u in keep { a[u] = ["Best Pick", "DupGroup-\(g.id)"] }
            for u in rej { a[u] = ["Duplicate (not best)", "DupGroup-\(g.id)"] }
            let gid = g.id
            Task.detached { let added = PhotosScript.addKeywords(a); await MainActor.run { self.decisions[gid]?.added = added; self.saveDecisions() } }
        }
        allGroups.removeAll { $0.id == g.id }
        marks[g.id] = nil
        undoStack.append(.group(g, idx))
        rebuildList()
        selID = list.isEmpty ? nil : list[min(idx, list.count - 1)].id
        lastAction = rej.isEmpty ? "Kept all \(keep.count)" : keep.isEmpty ? "All \(rej.count) marked to delete" : "Kept \(keep.count) · \(rej.count) marked to delete"
        refreshQueue()
    }

    enum AlbumAnswer { case keepToo, removeAnyway, cancel }
    /// Only asked when a photo marked ✕ is in one of the user's albums and no kept photo is in that album.
    private func askAboutAlbums(_ loss: [(Int, [String])]) -> AlbumAnswer {
        func names(_ a: [String]) -> String { a.map { "“\($0)”" }.joined(separator: " and ") }
        let a = NSAlert()
        if loss.count == 1, let (n, al) = loss.first {
            a.messageText = "Photo \(n) is in your \(names(al)) album\(al.count > 1 ? "s" : "")"
            a.informativeText = "Removing it also takes it out of \(al.count > 1 ? "those albums" : "that album"). The photo you're keeping isn't in \(al.count > 1 ? "them" : "it")."
            a.addButton(withTitle: "Keep it too")
        } else {
            a.messageText = "\(loss.count) of the photos you're removing are in your albums"
            a.informativeText = loss.map { "Photo \($0.0): \(names($0.1))" }.joined(separator: "\n") + "\n\nRemoving them also takes them out of those albums."
            a.addButton(withTitle: "Keep them too")
        }
        a.addButton(withTitle: "Remove anyway")
        a.addButton(withTitle: "Cancel")
        switch a.runModal() {
        case .alertFirstButtonReturn: return .keepToo
        case .alertSecondButtonReturn: return .removeAnyway
        default: return .cancel
        }
    }

    func undo() {
        guard let u = undoStack.popLast() else { return showToast("Nothing to undo") }
        switch u {
        case .group(let g, let idx):
            guard undoGroup(g.id) else { return }
            allGroups.append(g)
            rebuildList()
            if view == .review || view == .suggested { selID = g.id; _ = idx }
        case .video(let v, let idx):
            if videoDecisions[v.id]?.deleted == true { return showToast("Already deleted, can't undo") }
            if let rec = videoDecisions.removeValue(forKey: v.id), !rec.added.isEmpty {
                Task.detached { PhotosScript.removeKeywords([v.id: rec.added]) }
            }
            saveVideoDecisions()
            videos.insert(v, at: min(idx, videos.count)); videoSel = v.id
        }
        refreshQueue(); lastAction = undoStack.isEmpty ? nil : "Undone"; showToast("Undone")
    }

    /// Takes back one group decision. Returns false if its photos were already deleted.
    @discardableResult func undoGroup(_ id: String) -> Bool {
        guard let rec = decisions[id] else { return false }
        if !rec.deleted.isEmpty { showToast("Some of these were already deleted, so this can't be undone"); return false }
        decisions[id] = nil; saveDecisions()
        if !rec.added.isEmpty { let a = rec.added; Task.detached { PhotosScript.removeKeywords(a) } }
        return true
    }

    func undoDone(_ id: String) {
        guard undoGroup(id) else { return }
        rebuildDone(); doneSel = doneList.first?.id
        regroup(); refreshQueue()
        showToast("Undone. The group is back in To Review.")
    }

    func rebuildDone() {
        doneList = decisions.map { k, d in
            DoneItem(id: k, time: d.time, items: d.keep + d.rejected, keep: Set(d.keep), deleted: Set(d.deleted), rejected: d.rejected.count)
        }.sorted { $0.time > $1.time }
        if doneSel == nil || !doneList.contains(where: { $0.id == doneSel }) { doneSel = doneList.first?.id }
    }

    // MARK: videos

    func loadVideos() {
        let age = videoAgeDays, bySize = videoSortBySize, dec = videoDecisions, minBytes = Int64(videoMinMB) * 1_000_000
        Task.detached(priority: .utility) {
            let cutoff = Date().addingTimeInterval(-Double(age) * 86400)
            let vs = PhotoLibrary.shared.fetchVideos().filter { ($0.creationDate ?? .distantFuture) < cutoff && dec[Lib.uuid($0)] == nil }
            var items = vs.map { a -> VideoItem in
                let res = PHAssetResource.assetResources(for: a).first { $0.type == .video }
                return VideoItem(id: Lib.uuid(a), date: a.creationDate ?? .distantPast, duration: a.duration,
                                 size: PhotoLibrary.shared.fileSize(a), name: res?.originalFilename ?? "Video")
            }
            items = items.filter { $0.size >= minBytes }
            items.sort { bySize ? $0.size > $1.size : $0.date < $1.date }
            await MainActor.run {
                self.videos = items
                if self.videoSel == nil || !items.contains(where: { $0.id == self.videoSel }) { self.videoSel = items.first?.id }
            }
        }
    }

    func decideVideo(_ action: String) {
        guard let id = videoSel, let idx = videos.firstIndex(where: { $0.id == id }) else { return }
        let v = videos[idx]
        var rec = VideoDecision(action: action, time: Date().timeIntervalSince1970)
        if settings.addKeywords {
            let kw = action == "save" ? "save" : "archive"
            let added = PhotosScript.addKeywords([id: [kw]])[id] ?? []
            rec.added = added
        }
        videoDecisions[id] = rec; saveVideoDecisions()
        videos.remove(at: idx)
        videoSel = videos.isEmpty ? nil : videos[min(idx, videos.count - 1)].id
        undoStack.append(.video(v, idx))
        lastAction = action == "save" ? "Kept the video" : "Video ready to delete"
        refreshQueue()
    }

    // MARK: delete list

    func refreshQueue() {
        let dec = decisions, vdec = videoDecisions
        Task.detached(priority: .utility) {
            let kept = Set(dec.values.flatMap { $0.keep })
            var want = Set<String>()
            for d in dec.values { let gone = Set(d.deleted); for u in d.rejected where !gone.contains(u) { want.insert(u) } }
            for (u, r) in vdec where r.action == "archive" && !r.deleted { want.insert(u) }
            want.subtract(kept)
            let live = PhotoLibrary.shared.assets(Array(want))
            let bytes = live.values.reduce(Int64(0)) { $0 + PhotoLibrary.shared.fileSize($1) }
            await MainActor.run { self.queueIDs = Array(live.keys); self.queueBytes = bytes }
        }
    }

    func deleteQueue() {
        guard !queueIDs.isEmpty, !deleting else { return }
        // No confirm of our own: macOS always asks "Allow Photo Triage to delete N items?" itself.
        deleting = true
        let ids = queueIDs
        Task {
            let r = await PhotoLibrary.shared.delete(ids)
            deleting = false
            if r.cancelled { return showToast("Nothing was deleted") }
            if !r.ok { return showToast("Couldn't delete: \(r.error ?? "unknown")") }
            let gone = Set(r.gone)
            for (k, var d) in decisions {
                let newly = d.rejected.filter { gone.contains($0) && !d.deleted.contains($0) }
                if !newly.isEmpty { d.deleted += newly; decisions[k] = d }
            }
            for (k, var v) in videoDecisions where gone.contains(k) && v.action == "archive" { v.deleted = true; videoDecisions[k] = v }
            saveDecisions(); saveVideoDecisions()
            undoStack.removeAll()
            showToast("Moved \(gone.count) to Recently Deleted")
            refreshQueue(); if view == .done { rebuildDone() }
        }
    }

    // MARK: viewer

    func openViewer(_ items: [String], at i: Int, groupID: String?, readOnlyKeep: Set<String>? = nil) {
        viewer = ViewerState(items: items, index: i, groupID: groupID, readOnlyKeep: readOnlyKeep)
    }
    func stepViewer(_ d: Int) {
        guard var v = viewer else { return }
        let j = v.index + d
        guard j >= 0 && j < v.items.count else { return }
        v.index = j; viewer = v
    }
    func closeViewer() {
        if let v = viewer, v.groupID != nil { focus = v.index }
        viewer = nil
    }

    // MARK: keyboard

    private var monitor: Any?
    weak var mainWindow: NSWindow?
    func installKeys() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.phase == .main, e.window === self.mainWindow else { return e }
            if e.window?.firstResponder is NSTextView { return e }
            if e.modifierFlags.contains(.command) { return e }
            return self.handleKey(e) ? nil : e
        }
    }
    private func handleKey(_ e: NSEvent) -> Bool {
        if let v = viewer {
            switch e.keyCode {
            case 53: closeViewer()
            case 123: stepViewer(-1)
            case 124: stepViewer(1)
            case 49: if let gid = v.groupID, let g = list.first(where: { $0.id == gid }) { toggle(g, v.items[v.index]) }
            default: break
            }
            return true
        }
        switch e.keyCode {
        case 125, 126:
            let d = e.keyCode == 125 ? 1 : -1
            switch view {
            case .videos: if let i = videos.firstIndex(where: { $0.id == videoSel }), videos.indices.contains(i + d) { videoSel = videos[i + d].id }
            case .done: if let i = doneList.firstIndex(where: { $0.id == doneSel }), doneList.indices.contains(i + d) { doneSel = doneList[i + d].id }
            default: if let i = list.firstIndex(where: { $0.id == selID }), list.indices.contains(i + d) { selID = list[i + d].id }
            }
            return true
        case 123: if view == .review || view == .suggested { focus = max(0, focus - 1) }; return true
        case 124: if let g = selected { focus = min(g.size - 1, focus + 1) }; return true
        case 49: if let g = selected, g.uuids.indices.contains(focus) { toggle(g, g.uuids[focus]) }; return true
        case 36, 76: if view == .review || view == .suggested { approve() }; return true
        default: return false
        }
    }

    // MARK: saving

    func saveDecisions() { Store.save(decisions, "decisions.json") }
    func saveVideoDecisions() { Store.save(videoDecisions, "video_decisions.json") }
    func savePicks() { Store.save(picks, "picks.json") }
    private var pickSaveTask: Task<Void, Never>?
    private func savePicksSoon() {
        pickSaveTask?.cancel()
        pickSaveTask = Task { try? await Task.sleep(nanoseconds: 1_500_000_000); if !Task.isCancelled { savePicks() } }
    }

    func showToast(_ s: String) {
        toast = s; toastTask?.cancel()
        toastTask = Task { try? await Task.sleep(nanoseconds: 3_500_000_000); if !Task.isCancelled { toast = nil } }
    }

    func resetAIPicks() { picks = picks.filter { !$0.value.byAI }; savePicks(); rebuildList() }
    func rebuildFingerprints() { Fingerprints.shared.clear(); reload(index: true) }
}

func fmtBytes(_ b: Int64) -> String {
    let f = ByteCountFormatter(); f.countStyle = .file; return f.string(fromByteCount: b)
}
