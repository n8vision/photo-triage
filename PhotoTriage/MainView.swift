import SwiftUI
import AVKit
import Photos

// MARK: - Shared bits

let keepGreen = Color(red: 0.20, green: 0.70, blue: 0.33)
let dropRed = Color(red: 0.93, green: 0.26, blue: 0.22)

struct AsyncPhoto: View {
    let uuid: String
    var side: CGFloat = 400
    var fill = true
    @State private var img: NSImage?
    var body: some View {
        ZStack {
            Color.gray.opacity(0.15)
            if let img { Image(nsImage: img).resizable().aspectRatio(contentMode: fill ? .fill : .fit) }
        }
        .task(id: "\(uuid)@\(side)") {
            if let c = ImageCache.shared.cached(uuid, side) { img = c; return }
            img = await ImageCache.shared.image(uuid, side: side)
        }
    }
}

struct Tick: View {
    let keep: Bool?            // nil = not decided yet (faint)
    var size: CGFloat = 32
    var shadow = true
    var body: some View {
        ZStack {
            Circle().fill(keep == nil ? Color.black.opacity(0.28) : keep! ? keepGreen : dropRed)
            Image(systemName: keep == false ? "xmark" : "checkmark").font(.system(size: size * 0.46, weight: .heavy)).foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .overlay(Circle().stroke(.white, lineWidth: 2))
        .shadow(color: .black.opacity(shadow ? 0.12 : 0), radius: 1.5, y: 0.5)
        .help("Click to switch keep / remove")
    }
}

/// Small label on a photo: which of your albums it's in, or that it's an exact copy. Orange when that album would lose it.
struct InfoTag: View {
    let icon: String, text: String
    var warn = false
    var body: some View {
        HStack(spacing: 5) { Image(systemName: icon).font(.system(size: 10.5, weight: .semibold)); Text(text).lineLimit(1) }
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 8).frame(minHeight: 22)
            .background(warn ? Color.orange.opacity(0.95) : Color.black.opacity(0.55), in: Capsule())
    }
}

struct PhotoTags: View {
    @Environment(AppState.self) var state
    let g: DupGroup, uuid: String
    var body: some View {
        let al = state.albums(uuid), same = state.isExactCopy(g, uuid)
        let n = (g.uuids.firstIndex(of: uuid) ?? 0) + 1
        let losing = Set(state.albumLoss(g, keep: state.keepOf(g)).first { $0.0 == n }?.1 ?? [])
        if !al.isEmpty || same {
            HStack(spacing: 6) {
                ForEach(al.prefix(2), id: \.self) { a in
                    InfoTag(icon: "rectangle.stack", text: a, warn: losing.contains(a))
                        .help(losing.contains(a) ? "In your “\(a)” album. Removing this photo takes it out of that album too." : "In your “\(a)” album")
                }
                if al.count > 2 { InfoTag(icon: "plus", text: "\(al.count - 2) more").help(al.dropFirst(2).joined(separator: ", ")) }
                if same { InfoTag(icon: "doc.on.doc", text: "Exact copy").help("The same file as another photo here, so it doesn't matter which you keep") }
            }
        }
    }
}

struct Badge: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 12.5, weight: .bold)).foregroundStyle(.white)
            .padding(.horizontal, 8).frame(minWidth: 24, minHeight: 24)
            .background(.black.opacity(0.55), in: Capsule())
    }
}

func dayTitle(_ d: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year) ? "EEEE, MMMM d" : "EEEE, MMMM d, yyyy"
    return f.string(from: d)
}
func shortDay(_ d: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year) ? "EEE, MMM d" : "MMM d, yyyy"
    return f.string(from: d)
}
func timeText(_ d: Date) -> String { let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none; return f.string(from: d) }

// MARK: - Main window

struct MainView: View {
    @Environment(AppState.self) var state
    var body: some View {
        @Bindable var st = state
        NavigationSplitView {
            Sidebar().navigationSplitViewColumnWidth(min: 210, ideal: 236, max: 280)
        } content: {
            Group {
                switch state.view {
                case .videos: VideoList()
                case .done: DoneList()
                default: GroupList()
                }
            }
            .navigationSplitViewColumnWidth(min: 360, ideal: 410, max: 480)
        } detail: {
            Group {
                switch state.view {
                case .videos: VideoDetail()
                case .done: DoneDetail()
                default: GroupDetail()
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) { SettingsLink { Image(systemName: "gearshape") }.help("Settings (⌘,)") }
        }
        .overlay(alignment: .top) {
            // Messages appear at the top, away from the buttons, and never block a click.
            if let t = state.toast {
                Text(t).font(.callout.weight(.medium)).foregroundStyle(.white).padding(.horizontal, 16).padding(.vertical, 9)
                    .background(.black.opacity(0.78), in: Capsule()).padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity)).allowsHitTesting(false)
            }
        }
        .overlay { if state.viewer != nil { ViewerView().transition(.opacity) } }
        .animation(.easeOut(duration: 0.15), value: state.toast)
        .animation(.easeOut(duration: 0.12), value: state.viewer != nil)
    }
}

/// Sidebar card: how far through you are, and what the AI is doing.
struct ProgressCard: View {
    @Environment(AppState.self) var state
    var body: some View {
        let done = state.doneCount, total = done + state.reviewCount
        VStack(alignment: .leading, spacing: 10) {
            if let ix = state.indexing {
                Text("Looking through your photos").font(.subheadline.weight(.semibold))
                ProgressView(value: Double(ix.done), total: Double(max(ix.total, 1))).tint(.accentColor)
                Text("\(ix.done.formatted()) of \(ix.total.formatted())").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            } else if total > 0 {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(done.formatted())").font(.title3.weight(.semibold)).monospacedDigit().contentTransition(.numericText())
                    Text("of \(total.formatted()) groups done").font(.caption).foregroundStyle(.secondary)
                }
                ProgressView(value: Double(done), total: Double(total)).tint(keepGreen)
            }
            Divider().padding(.vertical, 2)
            HStack(spacing: 6) {
                Image(systemName: state.settings.aiReady ? "sparkles" : "leaf").foregroundStyle(state.aiBlocked != nil ? dropRed : .accentColor)
                Text(state.aiNote).font(.caption).foregroundStyle(state.aiBlocked != nil ? dropRed : .secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
        .animation(.snappy, value: done)
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @Environment(AppState.self) var state
    var body: some View {
        @Bindable var st = state
        List(selection: Binding(get: { state.view }, set: { if let v = $0 { state.view = v } })) {
            Section("Review") {
                row("To Review", "tray.full", state.reviewCount).tag(ViewKind.review)
                row("Big Old Videos", "video", state.videos.count).tag(ViewKind.videos)
            }
            Section("History") { row("Done", "checkmark.circle", state.doneCount).tag(ViewKind.done) }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { VStack(spacing: 10) { ProgressCard(); QueueBox() }.padding(12) }
    }
    func row(_ title: String, _ icon: String, _ n: Int) -> some View {
        HStack {
            Label(title, systemImage: icon).font(.system(size: 14.5))
            Spacer()
            Text(n.formatted()).font(.system(size: 13.5)).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

struct QueueBox: View {
    @Environment(AppState.self) var state
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ready to delete").font(.headline)
            Text(state.queueIDs.isEmpty ? "Nothing yet" : "\(state.queueIDs.count.formatted()) items · \(fmtBytes(state.queueBytes))")
                .font(.callout).foregroundStyle(.secondary).monospacedDigit().contentTransition(.numericText())
                .animation(.snappy, value: state.queueIDs.count)
            if !state.queueIDs.isEmpty {
                Button { state.deleteQueue() } label: {
                    Text(state.deleting ? "Deleting…" : "Delete them now…").font(.callout.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 3)
                }
                .buttonStyle(.borderedProminent).tint(dropRed).disabled(state.deleting)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
    }
}

// MARK: - Group list

struct GroupList: View {
    @Environment(AppState.self) var state
    var body: some View {
        @Bindable var st = state
        VStack(spacing: 0) {
            Picker("Sort", selection: Binding(get: { state.sort }, set: { state.sort = $0 })) {
                ForEach(SortKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
        ScrollViewReader { proxy in
            List(selection: $st.selID) {
                if state.list.isEmpty {
                    Text(state.indexing != nil || !state.firstGroupingDone ? "Finding similar photos…" : "Nothing here. Nice work.")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 40)
                }
                ForEach(state.list) { g in GroupRow(g: g).tag(g.id).id(g.id).onAppear { state.ensurePick(g) } }
            }
            .listStyle(.inset)
            .id(state.sort)
            .onChange(of: state.selID) { _, id in if let id { withAnimation(nil) { proxy.scrollTo(id) } } }
            .onChange(of: state.sort) { DispatchQueue.main.async { if let id = state.selID { proxy.scrollTo(id, anchor: .center) } } }
        }
        }
        .navigationTitle("To Review")
    }
}

struct RowMarker: View {
    @Environment(AppState.self) var state
    let g: DupGroup
    var body: some View {
        if state.aiBusy.contains(g.id) || (state.waitingForAI(g) && state.aiBlocked == nil) {
            ProgressView().controlSize(.mini)
        } else if state.picks[g.key]?.byAI == true && !state.seenAI.contains(g.key) {
            Image(systemName: "sparkles").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(state.selID == g.id ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint)).help("New AI suggestion")
        } else { Color.clear }
    }
}

struct GroupRow: View {
    @Environment(AppState.self) var state
    let g: DupGroup
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RowMarker(g: g).frame(width: 14, height: 14).padding(.top, 4)
            ZStack(alignment: .topLeading) {
                ForEach(Array(g.uuids.prefix(3).enumerated().reversed()), id: \.offset) { n, u in
                    AsyncPhoto(uuid: u, side: 200).frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                        .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                        .offset(x: CGFloat(n) * 10, y: CGFloat(n) * 5)
                }
            }
            .frame(width: 92, height: 82, alignment: .topLeading)
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(shortDay(g.start)).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(timeText(g.start)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: 8) {
                    Text("\(g.size) photos").font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1)
                    chip.fixedSize().layoutPriority(1)
                }
            }
        }
        .padding(.vertical, 6)
    }
    @ViewBuilder var chip: some View {
        let on = state.selID == g.id   // .primary turns white on the blue row and dark on the grey one
        if state.waitingForAI(g) {
            Text(state.aiBusy.contains(g.id) ? "AI is choosing…" : "waiting for AI").font(.caption).foregroundStyle(on ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
        } else if !state.isMarked(g) {
            Text("not looked at yet").font(.caption).foregroundStyle(.tertiary)
        } else {
            let n = g.size - state.keepOf(g).count
            if n > 0 {
                HStack(spacing: 5) {
                    Text("\(n) duplicate\(n == 1 ? "" : "s")")
                    if let b = state.freed(g) { Text("·").opacity(0.6); Text(fmtBytes(b)) }
                }
                .font(.system(size: 12, weight: .semibold)).monospacedDigit().lineLimit(1)
                .foregroundStyle(on ? AnyShapeStyle(.primary) : AnyShapeStyle(dropRed))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(on ? AnyShapeStyle(.primary.opacity(0.16)) : AnyShapeStyle(dropRed.opacity(0.12)), in: Capsule())
            }
        }
    }
}

// MARK: - Group detail

struct GroupDetail: View {
    @Environment(AppState.self) var state
    var body: some View {
        if let g = state.selected {
            GroupDetailBody(g: g).id(g.id)
        } else {
            ContentUnavailableView(state.firstGroupingDone && state.indexing == nil ? "All clear" : "Finding similar photos…",
                                   systemImage: state.firstGroupingDone && state.indexing == nil ? "checkmark.circle" : "magnifyingglass",
                                   description: Text(state.firstGroupingDone && state.indexing == nil ? "Nothing left to review here." : "This takes a few minutes the first time."))
        }
    }
}

struct GroupDetailBody: View {
    @Environment(AppState.self) var state
    let g: DupGroup
    @State private var summaryOpen = false

    var body: some View {
        let pick = state.pick(g), keep = state.keepOf(g), marked = state.isMarked(g)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(dayTitle(g.start)).font(.system(size: 26, weight: .bold))
                    Spacer()
                    if state.settings.aiReady {
                        Button(state.askingAgain == g.id || state.aiBusy.contains(g.id) ? "Looking…" : "Ask AI again") { state.askAgain(g) }
                            .disabled(state.askingAgain == g.id)
                    }
                    Button("Show in Photos") { PhotosScript.reveal(g.uuids[min(state.focus, g.size - 1)]) }
                }
                Text("\(timeText(g.start)) · \(g.size) similar photos" + (marked && keep.count < g.size ? (state.freed(g).map { " · removing \(g.size - keep.count) frees \(fmtBytes($0))" } ?? "") : ""))
                    .font(.system(size: 14)).foregroundStyle(.secondary)
                AIStatusBox(g: g, pick: pick, open: $summaryOpen).padding(.top, 6)
            }
            .padding(.horizontal, 24).padding(.top, 16)

            Stage(g: g, pick: pick, keep: keep, marked: marked).padding(.horizontal, 24).padding(.vertical, 14)

            UndoLine().padding(.horizontal, 24).padding(.bottom, 6)
            HStack(spacing: 12) {
                if !keep.isEmpty {
                    Button { state.markAllRemove(g) } label: {
                        HStack(spacing: 8) { Tick(keep: false, size: 24, shadow: false); Text("All").font(.system(size: 15, weight: .semibold)) }
                            .padding(.horizontal, 16).frame(height: 54)
                            .background(dropRed.opacity(0.12), in: RoundedRectangle(cornerRadius: 12)).foregroundStyle(dropRed)
                    }.buttonStyle(.plain).help("Mark every photo with ✕")
                }
                ApproveButton(keep: keep.count, drop: g.size - keep.count, waiting: state.waitingForAI(g)) { state.approve() }
            }
            .padding(.horizontal, 24).padding(.bottom, 18)
        }
    }
}

/// A small line above the buttons: what you just did, and a way to undo it. Always the same height, so nothing jumps.
struct UndoLine: View {
    @Environment(AppState.self) var state
    var body: some View {
        HStack(spacing: 6) {
            if let last = state.lastAction, !state.undoStack.isEmpty {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(keepGreen)
                Text(last).foregroundStyle(.secondary)
                Text("·").foregroundStyle(.tertiary)
                Button { state.undo() } label: {
                    HStack(spacing: 4) { Text("Undo"); Text("⌘Z").font(.system(size: 10.5, weight: .medium)).padding(.horizontal, 4).padding(.vertical, 1).background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 3)) }
                }.buttonStyle(.plain).foregroundStyle(.tint)
            }
            Spacer()
        }
        .font(.system(size: 12.5)).frame(height: 18)
    }
}

/// The box under the date: the AI's summary, or an honest "waiting" state with a way to jump the queue.
struct AIStatusBox: View {
    @Environment(AppState.self) var state
    let g: DupGroup, pick: Pick?
    @Binding var open: Bool
    var body: some View {
        let ai = state.settings.aiReady
        HStack(alignment: .center, spacing: 10) {
            if ai && pick?.byAI != true && state.aiBlocked == nil && (state.aiBusy.contains(g.id) || state.askingAgain == g.id) {
                ProgressView().controlSize(.small)
                Text("The AI is choosing the best photos. This takes about 5 to 10 seconds.").foregroundStyle(.secondary)
                Spacer()
            } else if ai && pick?.byAI != true {
                Image(systemName: "hourglass").foregroundStyle(.secondary)
                Text(state.aiBlocked ?? (state.marks[g.id] != nil ? "You're choosing yourself. The AI hasn't looked at this group." : state.aiFailed.contains(g.id) ? "The AI couldn't look at this group, so this is a best guess from sharpness, hearts and edits." : state.aiWaiting(g.id) ? "Waiting for the AI. It will start on this group next." : "The AI hasn't looked at this group yet."))
                    .foregroundStyle(.secondary)
                Spacer()
                if state.aiBlocked == nil { Button("Ask AI now") { state.askAgain(g) }.controlSize(.small) }
            } else if let p = pick, p.byAI {
                Image(systemName: "sparkles").foregroundStyle(.tint)
                Text(p.summary).lineLimit(open ? nil : 2).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Image(systemName: "leaf").foregroundStyle(.tint)
                Text(pick == nil ? "Working out a best guess…" : "Best guess from sharpness, hearts and edits. Add an AI key in Settings for smarter picks.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: 15))
        .padding(12).frame(minHeight: 48).background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle()).onTapGesture { open.toggle() }
    }
}

struct ApproveButton: View {
    let keep: Int, drop: Int
    var waiting = false
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 22) {
                Spacer()
                if waiting {
                    ProgressView().controlSize(.small)
                    Text("The AI is choosing…").font(.system(size: 16, weight: .semibold)).foregroundStyle(.secondary)
                } else {
                    if keep > 0 { part(true, drop == 0 ? "Keep all \(keep)" : "Keep \(keep)") }
                    if drop > 0 { part(false, keep == 0 ? "Remove all \(drop)" : "Remove \(drop)") }
                }
                Spacer()
            }
            .overlay(alignment: .trailing) { if !waiting { Text("return ↩").font(.caption).foregroundStyle(.secondary).padding(.trailing, 16) } }
            .frame(height: 54).frame(maxWidth: .infinity)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.15)))
            .shadow(color: .black.opacity(hover ? 0.16 : 0.08), radius: hover ? 8 : 4, y: hover ? 3 : 1)
            .offset(y: hover ? -1 : 0)
        }
        .buttonStyle(.plain).disabled(waiting).onHover { hover = $0 && !waiting }.animation(.easeOut(duration: 0.12), value: hover)
        .help(waiting ? "Wait for the AI, or tap the circles on the photos to choose yourself" : "")
    }
    func part(_ k: Bool, _ t: String) -> some View {
        HStack(spacing: 8) { Tick(keep: k, size: 24, shadow: false); Text(t).font(.system(size: 16, weight: .semibold)) }
    }
}

/// Lays photos out as large as possible: tries every column count and keeps the one with the most photo area.
struct Stage: View {
    @Environment(AppState.self) var state
    let g: DupGroup, pick: Pick?, keep: Set<String>, marked: Bool
    let gap: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let aspects = g.uuids.map { state.info[$0]?.aspect ?? 1 }
            let lay = layout(aspects, geo.size)
            VStack(spacing: gap) {
                ForEach(0..<lay.rows.count, id: \.self) { r in
                    HStack(spacing: gap) {
                        ForEach(lay.rows[r], id: \.self) { i in
                            PhotoCell(g: g, index: i, pick: pick, keep: keep.contains(g.uuids[i]), marked: marked)
                                .frame(width: lay.sizes[i].width, height: lay.sizes[i].height)
                        }
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    func layout(_ a: [CGFloat], _ box: CGSize) -> (rows: [[Int]], sizes: [CGSize]) {
        let n = a.count
        var best: (area: CGFloat, cols: Int, sizes: [CGSize]) = (-1, 1, [])
        for cols in 1...max(1, n) {
            let rows = Int(ceil(Double(n) / Double(cols)))
            let cw = (box.width - gap * CGFloat(cols - 1)) / CGFloat(cols), ch = (box.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
            guard cw > 20, ch > 20 else { continue }
            let sizes = a.map { r -> CGSize in r > cw / ch ? CGSize(width: cw, height: cw / r) : CGSize(width: ch * r, height: ch) }
            let area = sizes.reduce(0) { $0 + $1.width * $1.height }
            if area > best.area { best = (area, cols, sizes) }
        }
        if best.sizes.isEmpty { best.sizes = a.map { _ in CGSize(width: 60, height: 60) } }
        let rows = stride(from: 0, to: n, by: best.cols).map { Array($0..<min($0 + best.cols, n)) }
        return (rows, best.sizes)
    }
}

struct PhotoCell: View {
    @Environment(AppState.self) var state
    let g: DupGroup, index: Int, pick: Pick?, keep: Bool, marked: Bool
    @State private var hover = false
    var uuid: String { g.uuids[index] }

    var body: some View {
        let reason = pick?.reasons[uuid] ?? ""
        AsyncPhoto(uuid: uuid, side: 1024)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .bottom) {
                if hover && (marked || !reason.isEmpty) {
                    VStack(alignment: .leading, spacing: 2) {
                        if marked { Text(keep ? "Keep" : "Remove").font(.system(size: 13, weight: .bold)).foregroundStyle(keep ? Color(red: 0.56, green: 0.94, blue: 0.66) : Color(red: 1, green: 0.54, blue: 0.5)) }
                        if !reason.isEmpty { Text(reason).font(.system(size: 14)).foregroundStyle(.white) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 44).padding(.bottom, 14)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.55), .black.opacity(0.8)], startPoint: .top, endPoint: .bottom))
                    .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12))
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 8) {
                    Badge(text: "\(index + 1)")
                    if pick?.best == uuid { Badge(text: pick?.byAI == true ? "★ AI's pick" : "★ Best guess") }
                }.padding(12).allowsHitTesting(false)
            }
            .overlay(alignment: .bottomLeading) {
                if !(hover && (marked || !reason.isEmpty)) { PhotoTags(g: g, uuid: uuid).padding(12) }
            }
            .overlay(alignment: .topTrailing) {
                Button { state.focus = index; state.toggle(g, uuid) } label: { Tick(keep: marked ? keep : nil) }
                    .buttonStyle(.plain).padding(12)
            }
            .contentShape(Rectangle())
            .onTapGesture { state.focus = index; state.openViewer(g.uuids, at: index, groupID: g.id) }
            .onHover { hover = $0; if $0 { state.focus = index } }
            .cursor(.pointingHand)
    }
}

extension View {
    func cursor(_ c: NSCursor) -> some View { onHover { $0 ? c.push() : NSCursor.pop() } }
}

// MARK: - Full-screen viewer

struct ViewerView: View {
    @Environment(AppState.self) var state
    var body: some View {
        if let v = state.viewer {
            let u = v.items[v.index]
            let g = v.groupID.flatMap { id in state.list.first { $0.id == id } }
            ZStack {
                Color.black.opacity(0.94).ignoresSafeArea().onTapGesture { state.closeViewer() }
                LargePhoto(uuid: u)
                    .overlay(alignment: .topLeading) {
                        HStack(spacing: 8) {
                            Badge(text: "\(v.index + 1)")
                            if let g, let p = state.pick(g), p.best == u { Badge(text: p.byAI ? "★ AI's pick" : "★ Best guess") }
                            if let g { PhotoTags(g: g, uuid: u) }
                        }.padding(16)
                    }
                    .overlay(alignment: .topTrailing) {
                        if let g {
                            Button { state.toggle(g, u) } label: { Tick(keep: state.isMarked(g) ? state.keepOf(g).contains(u) : nil, size: 44) }
                                .buttonStyle(.plain).padding(16)
                        } else if let k = v.readOnlyKeep { Tick(keep: k.contains(u), size: 44).padding(16) }
                    }
                    .padding(.horizontal, 90).padding(.vertical, 50)
                HStack {
                    navButton("chevron.left", disabled: v.index == 0) { state.stepViewer(-1) }
                    Spacer()
                    navButton("chevron.right", disabled: v.index == v.items.count - 1) { state.stepViewer(1) }
                }.padding(.horizontal, 24)
                VStack {
                    HStack { Spacer(); Button { state.closeViewer() } label: { Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white).frame(width: 36, height: 36).background(.white.opacity(0.14), in: Circle()) }.buttonStyle(.plain).help("Close (Esc)") }
                    Spacer()
                    Text("\(v.index + 1) of \(v.items.count)").foregroundStyle(.white.opacity(0.75)).font(.callout)
                }.padding(18)
            }
        }
    }
    func navButton(_ icon: String, disabled: Bool, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            Image(systemName: icon).font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 52, height: 52).background(.white.opacity(0.14), in: Circle())
        }.buttonStyle(.plain).disabled(disabled).opacity(disabled ? 0.2 : 1)
    }
}

/// Shows the cached preview straight away, then swaps in a sharp 2560-pixel version.
struct LargePhoto: View {
    let uuid: String
    @State private var img: NSImage?
    var body: some View {
        Group {
            if let img { Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 6)) }
            else { ProgressView().controlSize(.large).tint(.white) }
        }
        .task(id: uuid) {
            img = ImageCache.shared.cached(uuid, 1024)
            if let big = await ImageCache.shared.image(uuid, side: 2560) { img = big }
        }
    }
}

// MARK: - Videos

struct VideoList: View {
    @Environment(AppState.self) var state
    var body: some View {
        @Bindable var st = state
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("Age", selection: $st.videoAgeDays) { Text("Over 1 year").tag(365); Text("Over 2 years").tag(730); Text("Over 3 years").tag(1095) }.labelsHidden()
                Picker("Size", selection: $st.videoMinMB) { Text("Over 20 MB").tag(20); Text("Over 50 MB").tag(50); Text("Over 100 MB").tag(100); Text("Over 200 MB").tag(200) }.labelsHidden()
                Picker("Sort", selection: $st.videoSortBySize) { Text("Biggest").tag(true); Text("Oldest").tag(false) }.pickerStyle(.segmented).labelsHidden()
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
        List(selection: $st.videoSel) {
            if state.videos.isEmpty { Text("No big old videos in this range.").foregroundStyle(.secondary) }
            ForEach(state.videos) { v in
                HStack(spacing: 12) {
                    AsyncPhoto(uuid: v.id, side: 200).frame(width: 88, height: 60).clipShape(RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 3) {
                        HStack { Text(fmtBytes(v.size)).font(.system(size: 15, weight: .semibold)); Spacer(); Text(durText(v.duration)).font(.caption).foregroundStyle(.secondary) }
                        Text(shortDay(v.date)).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 4).tag(v.id)
            }
        }
        .listStyle(.inset)
        }
        .navigationTitle("Big Old Videos")
    }
}

func durText(_ s: Double) -> String { let m = Int(s) / 60, sec = Int(s) % 60; return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m):\(String(format: "%02d", sec))" }

struct VideoDetail: View {
    @Environment(AppState.self) var state
    var body: some View {
        if let id = state.videoSel, let v = state.videos.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(v.name).font(.system(size: 24, weight: .bold)).lineLimit(1)
                    Spacer()
                    Button("Show in Photos") { PhotosScript.reveal(v.id) }
                }
                Text("Taken \(dayTitle(v.date)) · \(fmtBytes(v.size)) · \(durText(v.duration)) long").foregroundStyle(.secondary)
                VideoPlayerView(uuid: v.id).id(v.id).clipShape(RoundedRectangle(cornerRadius: 12))
                UndoLine()
                HStack(spacing: 12) {
                    Button { state.decideVideo("archive") } label: {
                        HStack { Tick(keep: false, size: 24, shadow: false); Text("Remove").font(.system(size: 16, weight: .semibold)) }
                            .frame(maxWidth: .infinity).frame(height: 54).background(dropRed.opacity(0.12), in: RoundedRectangle(cornerRadius: 12)).foregroundStyle(dropRed)
                    }.buttonStyle(.plain)
                    Button { state.decideVideo("save") } label: {
                        HStack { Tick(keep: true, size: 24, shadow: false); Text("Keep").font(.system(size: 16, weight: .semibold)) }
                            .frame(maxWidth: .infinity).frame(height: 54).background(keepGreen.opacity(0.12), in: RoundedRectangle(cornerRadius: 12)).foregroundStyle(keepGreen)
                    }.buttonStyle(.plain)
                }
            }.padding(24)
        } else {
            ContentUnavailableView("No videos here", systemImage: "video", description: Text("Try a different age at the top of the list."))
        }
    }
}

/// The standard Mac video player. (SwiftUI's VideoPlayer crashes on this macOS.)
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView { let v = AVPlayerView(); v.controlsStyle = .floating; v.player = player; return v }
    func updateNSView(_ v: AVPlayerView, context: Context) { if v.player !== player { v.player = player } }
    static func dismantleNSView(_ v: AVPlayerView, coordinator: ()) { v.player?.pause(); v.player = nil }
}

struct VideoPlayerView: View {
    let uuid: String
    @State private var player: AVPlayer?
    var body: some View {
        ZStack {
            Color.black
            if let player { PlayerView(player: player) } else { ProgressView().tint(.white) }
        }
        .task {
            guard let a = PhotoLibrary.shared.asset(uuid), let box = await PhotoLibrary.shared.playerItem(a) else { return }
            player = AVPlayer(playerItem: box.item)
        }
        .onDisappear { player?.pause() }
    }
}

// MARK: - Done

struct DoneList: View {
    @Environment(AppState.self) var state
    var body: some View {
        @Bindable var st = state
        List(selection: $st.doneSel) {
            if state.doneList.isEmpty { Text("Nothing finished yet.").foregroundStyle(.secondary) }
            ForEach(state.doneList) { d in
                HStack(spacing: 12) {
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(d.items.prefix(3).enumerated().reversed()), id: \.offset) { n, u in
                            AsyncPhoto(uuid: u, side: 200).frame(width: 60, height: 60).clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                                .offset(x: CGFloat(n) * 9, y: CGFloat(n) * 4)
                        }
                    }.frame(width: 80, height: 70, alignment: .topLeading)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Done " + Date(timeIntervalSince1970: d.time).formatted(date: .abbreviated, time: .omitted)).font(.system(size: 14, weight: .semibold))
                        HStack(spacing: 6) {
                            let waiting = d.rejected - d.deleted.count
                            if waiting > 0 { chip("to delete \(waiting)") }
                            if !d.deleted.isEmpty { chip("deleted \(d.deleted.count)") }
                            if d.rejected == 0 { Text("kept all").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }.padding(.vertical, 4).tag(d.id)
            }
        }
        .listStyle(.inset)
        .navigationTitle("Done")
    }
    func chip(_ t: String) -> some View {
        Text(t).font(.system(size: 12, weight: .semibold)).foregroundStyle(dropRed).padding(.horizontal, 8).padding(.vertical, 3).background(dropRed.opacity(0.12), in: Capsule())
    }
}

struct DoneDetail: View {
    @Environment(AppState.self) var state
    var body: some View {
        if let id = state.doneSel, let d = state.doneList.first(where: { $0.id == id }) {
            let live = d.items.filter { !d.deleted.contains($0) }
            VStack(alignment: .leading, spacing: 12) {
                Text("Approved " + Date(timeIntervalSince1970: d.time).formatted(date: .complete, time: .shortened)).font(.system(size: 22, weight: .bold))
                Text(!d.deleted.isEmpty ? "\(d.deleted.count) deleted. They're in Recently Deleted in Photos for 30 days." : d.rejected > 0 ? "The ones marked ✕ are waiting in Ready to delete." : "You kept all of these.")
                    .foregroundStyle(.secondary)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) {
                        ForEach(Array(live.enumerated()), id: \.element) { i, u in
                            AsyncPhoto(uuid: u, side: 600).frame(height: 220).clipShape(RoundedRectangle(cornerRadius: 12))
                                .overlay(alignment: .topTrailing) { Tick(keep: d.keep.contains(u)).padding(10) }
                                .overlay(alignment: .topLeading) { Badge(text: "\(i + 1)").padding(10) }
                                .onTapGesture { state.openViewer(live, at: i, groupID: nil, readOnlyKeep: d.keep) }
                        }
                    }
                }
                HStack { Spacer(); Button("Undo this group") { state.undoDone(d.id) }.controlSize(.large).disabled(!d.deleted.isEmpty) }
            }.padding(24)
        } else {
            ContentUnavailableView("Nothing finished yet", systemImage: "checkmark.circle", description: Text("Approved groups show up here, so you can change your mind."))
        }
    }
}
