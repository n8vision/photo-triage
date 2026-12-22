import SwiftUI
import Photos

@main
struct PhotoTriageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var state = AppState.shared

    var body: some Scene {
        Window("Photo Triage", id: "main") {
            RootView()
                .environment(state)
                .environment(state.settings)
                .frame(minWidth: 1000, minHeight: 640)
                .onAppear { state.start(); state.installKeys() }
        }
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { state.undo() }.keyboardShortcut("z")
            }
        }
        SwiftUI.Settings {
            SettingsView().environment(state).environment(state.settings)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
}

struct RootView: View {
    @Environment(AppState.self) var state
    var body: some View {
        Group {
            switch state.phase {
            case .loading: Color.clear
            case .welcome, .denied, .aiSetup: OnboardingView()
            case .main: MainView()
            }
        }
        .background(WindowGrabber { state.mainWindow = $0 })
    }
}

/// Gives the app a handle on its own window, so keyboard shortcuts only act there.
struct WindowGrabber: NSViewRepresentable {
    let got: (NSWindow?) -> Void
    func makeNSView(context: Context) -> NSView { let v = NSView(); DispatchQueue.main.async { got(v.window) }; return v }
    func updateNSView(_ v: NSView, context: Context) { DispatchQueue.main.async { got(v.window) } }
}

// MARK: - First open

struct OnboardingView: View {
    @Environment(AppState.self) var state
    @Environment(Settings.self) var settings
    @State private var provider: Provider = .openai
    @State private var key = ""

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 26) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 104, height: 104)
                switch state.phase {
                case .welcome: welcome
                case .denied: denied
                default: aiSetup
                }
            }
            .frame(maxWidth: 560)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    var welcome: some View {
        VStack(spacing: 22) {
            Text("Photo Triage").font(.system(size: 34, weight: .bold))
            Text("Finds the near-identical photos in your library and helps you keep the best one.")
                .font(.title3).multilineTextAlignment(.center).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 14) {
                point("square.stack", "It groups photos taken moments apart that look almost the same.")
                point("checkmark.circle", "It suggests the best one. You decide what stays.")
                point("trash.slash", "Nothing is deleted until you press Delete. Even then, photos wait in Recently Deleted for 30 days.")
            }
            .padding(20).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
            Button { Task { await state.allowPhotos() } } label: {
                Text("Allow access to Photos").font(.title3.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            Text("Your Mac will ask once. Choose “Allow Full Access”.").font(.callout).foregroundStyle(.secondary)
        }
    }

    var denied: some View {
        VStack(spacing: 20) {
            Text("Photo Triage can't see your photos yet").font(.system(size: 26, weight: .bold)).multilineTextAlignment(.center)
            Text("Open System Settings, find Photo Triage in the list, and choose “Full Access”. Then come back here.")
                .font(.title3).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!)
            } label: { Text("Open System Settings").font(.title3.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 8) }
            .buttonStyle(.borderedProminent).controlSize(.large)
            Button("I've done it, check again") { state.recheckAccess() }.controlSize(.large)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in state.recheckAccess() }
    }

    var aiSetup: some View {
        VStack(spacing: 20) {
            Text("Want AI to help choose?").font(.system(size: 30, weight: .bold))
            Text("Optional. Without it, Photo Triage still finds every group and makes a best guess from sharpness and your hearts, edits and albums. With AI, it looks at faces, moments and framing, and matches people's choices much more often.")
                .font(.title3).multilineTextAlignment(.center).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 12) {
                Picker("Service", selection: $provider) {
                    ForEach(Provider.allCases.filter { $0 != .none }) { Text($0.label).tag($0) }
                }
                SecureField("Paste your API key", text: $key).textFieldStyle(.roundedBorder).font(.body.monospaced())
                HStack {
                    if let u = provider.keyURL { Link("Where do I get a key?", destination: u) }
                    Spacer()
                    Text("About 1 cent per group. Monthly limit $20, change it in Settings.").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(20).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
            HStack(spacing: 12) {
                Button { settings.provider = .none; state.finishOnboarding() } label: {
                    Text("Not now, use the free version").frame(maxWidth: .infinity).padding(.vertical, 6)
                }.controlSize(.large)
                Button {
                    settings.setKey(provider, key); settings.provider = provider; state.finishOnboarding()
                } label: { Text("Use AI").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6) }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(key.trimmingCharacters(in: .whitespaces).count < 10)
            }
            Text("With AI, each group's photos are sent to the AI service as small copies, with their size, whether you edited them, and the names of albums they're in. Your key is kept in your Mac's Keychain.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }

    func point(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.title3).foregroundStyle(.tint).frame(width: 26)
            Text(text).font(.body).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Settings (⌘,)

struct SettingsView: View {
    var body: some View {
        TabView {
            AISettings().tabItem { Label("AI", systemImage: "sparkles") }
            GroupingSettings().tabItem { Label("Grouping", systemImage: "square.stack.3d.up") }
            WhatHappensSettings().tabItem { Label("What Happens", systemImage: "checkmark.circle") }
            AdvancedSettings().tabItem { Label("Advanced", systemImage: "gearshape.2") }
        }
        .frame(width: 620, height: 600)
    }
}

struct AISettings: View {
    @Environment(AppState.self) var state
    @Environment(Settings.self) var settings
    @State private var keyDraft = ""
    @State private var editingKey = false

    var body: some View {
        @Bindable var s = settings
        let p = settings.provider
        Form {
            Section {
                Picker("AI service", selection: $s.provider) { ForEach(Provider.allCases) { Text($0.label).tag($0) } }
                    .onChange(of: settings.provider) { keyDraft = ""; editingKey = false; state.aiSettingsChanged() }
            } footer: {
                Text(p == .none ? "Free mode: Photo Triage makes a best guess from sharpness, hearts, edits and albums. Nothing leaves your Mac."
                                : "Sent to \(p.label) for each group: small copies of the photos, their size, whether you edited them, and the names of albums they're in. Nothing else leaves your Mac.")
            }

            if p != .none {
                Section("API key") {
                    if !settings.key(p).isEmpty && !editingKey {
                        HStack {
                            Label("Saved in your Mac's Keychain", systemImage: "checkmark.seal.fill").foregroundStyle(keepGreen)
                            Spacer()
                            Button("Replace…") { editingKey = true }
                        }
                    } else {
                        HStack {
                            SecureField("Paste your \(p.label) key", text: $keyDraft).textFieldStyle(.roundedBorder)
                            Button("Save") { settings.setKey(p, keyDraft); keyDraft = ""; editingKey = false; state.aiSettingsChanged() }
                                .buttonStyle(.borderedProminent).disabled(keyDraft.trimmingCharacters(in: .whitespaces).count < 10)
                        }
                        if let u = p.keyURL { Link("Where do I get a key?", destination: u).font(.callout) }
                    }
                }

                Section {
                    Picker("Model", selection: Binding(get: { settings.model(p) }, set: { settings.setModel(p, $0); state.aiSettingsChanged() })) {
                        ForEach(p.models, id: \.0) { Text($0.0).tag($0.0) }
                        if !p.models.contains(where: { $0.0 == settings.model(p) }) { Text(settings.model(p)).tag(settings.model(p)) }
                    }
                } footer: {
                    Text(p.models.first { $0.0 == settings.model(p) }?.1 ?? "")
                }

                Section {
                    Picker("How many to keep", selection: $s.keepStyle) {
                        Text("Fewer").tag("fewer"); Text("Balanced").tag("balanced"); Text("More").tag("more")
                    }.pickerStyle(.segmented)
                } footer: {
                    Text(["fewer": "Just the single best photo, unless another is a clearly different picture.",
                          "balanced": "Usually the best one, plus any that are genuinely different shots.",
                          "more": "Every good photo that offers something the others don't."][settings.keepStyle] ?? "")
                }

                Section {
                    LabeledContent("This month") {
                        VStack(alignment: .trailing, spacing: 6) {
                            Text("\(String(format: "$%.2f", state.spentThisMonth))" + (settings.monthlyLimit > 0 ? " of $\(Int(settings.monthlyLimit))" : "")).monospacedDigit()
                            if settings.monthlyLimit > 0 {
                                ProgressView(value: min(state.spentThisMonth, settings.monthlyLimit), total: settings.monthlyLimit).frame(width: 160)
                                    .tint(state.limitReached ? dropRed : .accentColor)
                            }
                        }
                    }
                    LabeledContent("Monthly limit") {
                        HStack(spacing: 4) {
                            Text("$")
                            TextField("", value: $s.monthlyLimit, format: .number.precision(.fractionLength(0))).frame(width: 60).multilineTextAlignment(.trailing)
                                .onSubmit { state.aiSettingsChanged() }
                        }
                    }
                    Toggle("Look at groups automatically", isOn: $s.autoScore)
                } header: { Text("Spending") } footer: {
                    Text("Roughly 1 cent per group. When the limit is reached the AI pauses until next month, and the free best guess carries on.")
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct GroupingSettings: View {
    @Environment(AppState.self) var state
    @Environment(Settings.self) var settings
    var body: some View {
        @Bindable var s = settings
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("How alike photos must look")
                        Spacer()
                        Text(String(format: "%.2f", settings.similarity) + (abs(settings.similarity - 0.80) < 0.005 ? "  ·  default" : ""))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(value: Binding(get: { settings.similarity }, set: { settings.similarity = ($0 * 100).rounded() / 100 }), in: 0.65...0.95,
                           onEditingChanged: { editing in if !editing { state.regroup() } })
                    HStack { Text("Looser, bigger groups"); Spacer(); Text("Stricter, smaller groups") }.font(.caption).foregroundStyle(.secondary)
                }
                Picker("Taken within", selection: $s.windowSeconds) {
                    Text("1 minute").tag(60.0); Text("5 minutes").tag(300.0); Text("15 minutes").tag(900.0); Text("1 hour").tag(3600.0)
                }
                .onChange(of: settings.windowSeconds) { state.regroup() }
            } footer: {
                Text("Photos join a group only if they were taken close together and look alike. Changes apply straight away.")
            }
            if abs(settings.similarity - 0.80) > 0.005 || settings.windowSeconds != 300 {
                Section { Button("Back to the defaults (0.80, 5 minutes)") { settings.similarity = 0.80; settings.windowSeconds = 300; state.regroup() } }
            }
        }
        .formStyle(.grouped)
    }
}

struct WhatHappensSettings: View {
    @Environment(Settings.self) var settings
    var body: some View {
        @Bindable var s = settings
        Form {
            Section {
                step("checkmark.circle.fill", keepGreen, "You press Keep / Remove", "Photos marked ✕ go into Ready to delete, at the bottom left. Nothing is deleted yet.")
                step("trash.circle.fill", dropRed, "You press Delete them now", "Your Mac asks you to confirm, then they move to Recently Deleted in Photos.")
                step("clock.arrow.circlepath", .secondary, "30 days to change your mind", "Recently Deleted keeps them for 30 days. If you use iCloud Photos, they leave your other devices too.")
            }
            Section {
                Toggle("Also tag photos in Photos", isOn: $s.addKeywords)
                    .onChange(of: settings.addKeywords) { _, on in
                        guard on else { return }
                        // Ask for the "control Photos" permission now, while the person is choosing this, not on their next Keep.
                        Task.detached {
                            let ok = PhotosScript.canControlPhotos()
                            await MainActor.run {
                                if !ok {
                                    settings.addKeywords = false
                                    let a = NSAlert()
                                    a.messageText = "Photo Triage isn't allowed to tag photos"
                                    a.informativeText = "To turn tagging on, open System Settings › Privacy & Security › Automation, and switch on Photos under Photo Triage."
                                    a.addButton(withTitle: "Open System Settings"); a.addButton(withTitle: "Cancel")
                                    if a.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!) }
                                }
                            }
                        }
                    }
            } footer: {
                Text("Adds “Best Pick” and “Duplicate (not best)” as keywords, so you can find them in Photos. The first time, your Mac asks if Photo Triage may control Photos.")
            }
        }
        .formStyle(.grouped)
    }
    func step(_ icon: String, _ color: Color, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(color).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) { Text(title).font(.headline); Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }.padding(.vertical, 2)
    }
}

struct AdvancedSettings: View {
    @Environment(AppState.self) var state
    @State private var confirmReindex = false
    @State private var confirmForget = false
    var body: some View {
        Form {
            Section("Your library") {
                LabeledContent("Photos looked at") { Text("\(Fingerprints.shared.count.formatted()) of \(state.info.count.formatted())").monospacedDigit() }
                if Fingerprints.shared.failed > 0 {
                    LabeledContent("Couldn't look at") { Text("\(Fingerprints.shared.failed.formatted())").monospacedDigit().foregroundStyle(dropRed) }
                }
            }
            Section {
                Button("Forget the AI's suggestions…") { confirmForget = true }
                    .confirmationDialog("Forget every AI suggestion? Groups will be looked at again, which costs money.", isPresented: $confirmForget) { Button("Forget", role: .destructive) { state.resetAIPicks() } }
                Button("Look through all photos again…") { confirmReindex = true }
                    .confirmationDialog("Look through every photo again? This takes a few minutes.", isPresented: $confirmReindex) { Button("Start") { state.rebuildFingerprints() } }
            } footer: { Text("You shouldn't need these. Your decisions are never affected.") }
            Section("Data") {
                LabeledContent("Saved in") { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Store.dir]) } }
            }
        }
        .formStyle(.grouped)
    }
}
