import SwiftUI
import UniformTypeIdentifiers

/// The full-screen batch import: pick any number of files, archives or folders, review what was found, then add it all.
struct AddGamesView: View {
    @Environment(AppModel.self) private var app
    @Environment(LibraryStore.self) private var library
    @Environment(ControllerManager.self) private var pad
    @Environment(\.dismiss) private var dismiss
    @State private var session = ImportSession()
    @State private var password = ""
    @State private var showPicker = false
    @State private var pickFolders = false
    @State private var installProblem: String?
    @State private var installNote: String?
    @State private var showSystemFiles = false
    /// Files waiting in Files › Texel › Import, offered here every time Add games opens.
    @State private var waitingImports: [URL] = []
    /// Save states from other emulators picked here, shown one after another (`OtherEmulatorStateSheet`).
    @State private var saveStates: [PendingSaveState] = []

    var body: some View {
        ZStack {
            AuroraBackground(intensity: 0.8)
            VStack(spacing: 0) {
                header
                if session.staged.isEmpty && !session.isScanning {
                    Spacer(minLength: 0)
                    intro
                    Spacer(minLength: 0)
                } else {
                    review
                    footer
                }
            }
        }
        .texelFileImporter(
            isPresented: $showPicker,
            allowedContentTypes: pickFolders ? [.folder] : [.data, .archive, .content],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                // Save states from other emulators open their own sheet; the rest are scanned as games.
                var games: [URL] = []
                for url in urls {
                    if let state = PendingSaveState.loadIfSaveState(url) { saveStates.append(state) } else { games.append(url) }
                }
                if !games.isEmpty { Task { await session.scan(games, library: library) } }
            }
        }
        .sheet(item: Binding(get: { saveStates.first }, set: { if $0 == nil, !saveStates.isEmpty { saveStates.removeFirst() } })) { file in
            Group { OtherEmulatorStateSheet(file: file) }.texelEnvironment()
        }
        .task {
            waitingImports = ImportFolder.waiting()
            let queued = app.pendingImports
            app.pendingImports = []
            if !queued.isEmpty { await session.scan(queued, library: library) }
        }
        .onAppear {
            pad.push("add") { command in
                switch command {
                case .back: close()
                case .confirm: if session.staged.isEmpty { pick(folders: false) } else { add() }
                default: break
                }
            }
        }
        .alert("Archive password", isPresented: Binding(get: { session.passwordPrompt != nil }, set: { _ in })) {
            SecureField("Password", text: $password)
            Button("Open") { session.answerPassword(password); password = "" }
                .disabled(password.isEmpty)
            Button("Skip", role: .cancel) { session.answerPassword(nil); password = "" }
        } message: { Text(session.passwordPrompt ?? "") }
        .alert("Some items weren’t installed", isPresented: Binding(get: { installProblem != nil }, set: { if !$0 { installProblem = nil } })) {
            Button("OK") { installProblem = nil; dismiss() }
        } message: { Text(installProblem ?? "") }
        .alert("Installed, but the game is missing", isPresented: Binding(get: { installNote != nil }, set: { if !$0 { installNote = nil } })) {
            Button("OK") { installNote = nil; dismiss() }
        } message: { Text(installNote ?? "") }
        .sheet(isPresented: $showSystemFiles) {
            NavigationStack {
                SystemFilesView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showSystemFiles = false } } }
            }
        }
        .onDisappear { session.cancelScan(); pad.pop("add") }
    }

    /// BIOS and key files the player added with their games: they went to System files, not the library.
    private var systemFilesNote: some View { doneNote(session.systemFileNotes, opensSystemFiles: true, id: "addGames.systemFiles") }

    /// LibCrypt data (.sbi) added to PlayStation games already in the library.
    private var addedToGameNote: some View { doneNote(session.addedToGameNotes, opensSystemFiles: false, id: "addGames.addedToGame") }

    private func doneNote(_ notes: [String], opensSystemFiles: Bool, id: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(Theme.graphite)
                    .frame(width: 20, height: 20)
                    .background(Theme.v, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(notes, id: \.self) { note in
                        Text(note)
                            .font(.footnote)
                            .foregroundStyle(Theme.wafer.opacity(0.85))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if opensSystemFiles {
                Button("Open System files") { showSystemFiles = true }
                    .font(.footnote.weight(.semibold))
                    .padding(.leading, 30)
                    .accessibilityIdentifier("addGames.openSystemFiles")
            }
        }
        .padding(12)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.1)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }

    // MARK: Sections

    private var header: some View {
        HStack {
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 15, weight: .bold))
                    .frame(width: 40, height: 40)
                    .contentCard(cornerRadius: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            Spacer()
            Text("Add games").font(Theme.display(19))
            Spacer()
            Color.clear.frame(width: 40, height: 40)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var intro: some View {
        VStack(spacing: 0) {
            Image(systemName: "square.and.arrow.down.on.square")
                .font(.system(size: 42, weight: .medium))
                .foregroundStyle(Theme.brandGradient)
                .padding(.bottom, 14)
            Text("Add as many as you like")
                .font(Theme.display(24)).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
            Text("Game files, folders or archives (ZIP, 7z, RAR and more). Texel identifies each game so you can review it first.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 22)
            pickerButtons(prominent: true)
            if !waitingImports.isEmpty {
                Button {
                    let files = waitingImports
                    waitingImports = []
                    Task { await session.scan(files, library: library) }
                } label: {
                    Label(String(format: "Add from the Import folder (%lld)".localized, waitingImports.count), systemImage: "tray.and.arrow.down")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .contentCard(cornerRadius: 16)
                }
                .buttonStyle(.plain)
                .disabled(session.isScanning || session.isCommitting)
                .padding(.top, 10)
                .accessibilityIdentifier("addGames.importFolder")
            }
            // Moving from another emulator app: its whole backup folder at once (OtherEmulatorBackupView).
            OtherEmulatorBackupButton()
                .font(.body.weight(.semibold))
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentCard(cornerRadius: 16)
                .padding(.top, 10)
                .disabled(session.isScanning || session.isCommitting)
            // The Files route, as one quiet line under the buttons rather than another paragraph above them.
            Label("Or copy games into Files › Texel › Import", systemImage: "folder")
                .font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)
            if !session.systemFileNotes.isEmpty { systemFilesNote.padding(.top, 12) }
            if !session.addedToGameNotes.isEmpty { addedToGameNote.padding(.top, 12) }
            ForEach(session.problems, id: \.self) { problem in ProblemNote(text: problem).padding(.top, 12) }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 28)
        .frame(maxWidth: 520)
        .contentCard(cornerRadius: 32)
        .padding(.horizontal, 20)
    }

    /// On the intro card the two choices stack full width; in the review footer they sit side by side and stack
    /// only when their labels don't fit (long languages, large text).
    private func pickerButtons(prominent: Bool) -> some View {
        Group {
            if prominent {
                VStack(spacing: 10) { pickerButtonPair(prominent: true) }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { pickerButtonPair(prominent: false) }
                    VStack(spacing: 8) { pickerButtonPair(prominent: false) }
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(session.isScanning || session.isCommitting)
    }

    @ViewBuilder private func pickerButtonPair(prominent: Bool) -> some View {
        pickerButton("Choose files", systemImage: "doc.on.doc", prominent: prominent, primary: true) { pick(folders: false) }
        pickerButton("Choose a folder", systemImage: "folder", prominent: prominent, primary: false) { pick(folders: true) }
    }

    private func pickerButton(_ title: String, systemImage: String, prominent: Bool, primary: Bool,
                              action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: prominent ? 16 : 13, style: .continuous)
        return Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                Text(title.localized).lineLimit(1)
            }
            .font(Theme.display(prominent ? 17 : 14, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, minHeight: prominent ? 52 : 40)
            .background {
                if primary { shape.fill(Theme.brandGradient) } else { shape.fill(.white.opacity(0.12)).overlay(shape.strokeBorder(.white.opacity(0.14))) }
            }
            .contentShape(shape)
        }
    }

    private var review: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let name = session.scanningName {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(name.isEmpty ? "Reading files" : "Reading \(name)").font(.callout).lineLimit(1).truncationMode(.middle)
                        }
                        Text((BackgroundWork.keepsRunningInBackground
                              ? "You can leave Texel while it reads your files. Its progress shows on the Lock Screen."
                              : "Keep Texel open while it reads your files. Leaving Texel pauses it.").localized)
                            .font(.caption).foregroundStyle(.white.opacity(0.6))
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                    .contentCard(cornerRadius: 16)
                }

                HStack {
                    Text(summary.localized).font(Theme.mono(13)).foregroundStyle(.white.opacity(0.75))
                    Spacer(minLength: 8)
                    // One console for every game in the list, when Texel guessed wrong for a whole batch.
                    if session.staged.filter({ !$0.isDuplicate }).count > 1 {
                        Menu {
                            Section("Change system for all") {
                                ForEach(GameSystem.available) { system in
                                    Button(system.name) {
                                        for game in session.staged where !game.isDuplicate && game.system != system {
                                            session.setSystem(system, for: game.id)
                                        }
                                    }
                                }
                            }
                        } label: {
                            Label("Change all", systemImage: "arrow.left.arrow.right")
                                .font(Theme.mono(11, weight: .semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 10).frame(minHeight: 30)
                                .background(.white.opacity(0.12), in: Capsule())
                        }
                        .accessibilityLabel("Change system for all")
                        .accessibilityIdentifier("addGames.changeAllSystems")
                    }
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 330), spacing: 12)], spacing: 12) {
                    ForEach(session.staged) { game in
                        StagedRow(game: game, session: session)
                    }
                }

                if !session.systemFileNotes.isEmpty { systemFilesNote }
                if !session.addedToGameNotes.isEmpty { addedToGameNote }
                ForEach(session.problems, id: \.self) { problem in ProblemNote(text: problem) }

                pickerButtons(prominent: false)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }

    private var footer: some View {
        Button(action: add) {
            HStack(spacing: 10) {
                if session.isCommitting { ProgressView().tint(.white) }
                Text(addTitle.localized).font(Theme.display(18))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: 560, minHeight: 56)
            .frame(maxWidth: .infinity)
            .background(Theme.brandGradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .opacity(canAdd ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .disabled(!canAdd)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        // A fade rather than a band, so the list doesn't end at a hard line above the button. It reaches the screen's side
        // edges too: on the iPhone Duo the status bar sits at the side, and a fade that stopped at the safe area left a dark
        // block with a hard edge under the button.
        .background(
            LinearGradient(colors: [.clear, Theme.graphite.opacity(0.7)], startPoint: .top, endPoint: .bottom),
            ignoresSafeAreaEdges: [.bottom, .horizontal])
    }

    // MARK: State

    private var canAdd: Bool {
        session.selectedCount > 0 && !session.isScanning && !session.isCommitting
    }

    private var addTitle: String {
        if session.isCommitting { return "Adding" }
        switch session.selectedCount {
        case 0: return "Nothing selected"
        case 1: return "Add 1 game"
        default: return String(format: "Add %lld games".localized, session.selectedCount)
        }
    }

    private var summary: String {
        var parts = [String(format: "%lld found".localized, session.staged.count)]
        if session.duplicateCount > 0 { parts.append(String(format: "%lld already in library".localized, session.duplicateCount)) }
        if !session.problems.isEmpty { parts.append(String(format: "%lld with problems".localized, session.problems.count)) }
        return parts.joined(separator: " · ")
    }

    private func pick(folders: Bool) {
        pickFolders = folders
        showPicker = true
    }

    private func add() {
        guard canAdd else { return }
        Task {
            _ = await session.commit(into: library)
            // Files copied into Texel › Import in the Files app are removed once they're in the library.
            ImportFolder.removeImported(session.committedSources)
            if !session.commitProblems.isEmpty {
                installProblem = (session.commitProblems + session.commitNotes).joined(separator: "\n\n")
            } else if !session.commitNotes.isEmpty {
                installNote = session.commitNotes.joined(separator: "\n\n")
            } else {
                dismiss()
            }
        }
    }

    private func close() {
        session.discard()
        dismiss()
    }
}

/// One game in the review list: cover, editable title, system and whether to include it.
private struct StagedRow: View {
    let game: StagedGame
    let session: ImportSession

    var body: some View {
        HStack(spacing: 12) {
            cover
            VStack(alignment: .leading, spacing: 5) {
                TextField("Title", text: Binding(get: { game.title }, set: { session.setTitle($0, for: game.id) }))
                    .font(Theme.display(16, weight: .semibold))
                    .foregroundStyle(.white)
                    .submitLabel(.done)
                HStack(spacing: 4) {
                    if game.databaseName != nil && !game.isDuplicate {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.v)
                            .accessibilityLabel("Identified from the file's contents")
                    }
                    Text(game.isDuplicate ? "Already in your library".localized : "\(game.source) · \(game.sizeText)")
                        .foregroundStyle(game.isDuplicate ? .orange : .white.opacity(0.6))
                        .lineLimit(1).truncationMode(.middle)
                }
                .font(.caption)
                Menu {
                    ForEach(GameSystem.available) { system in
                        Button(system.name) { session.setSystem(system, for: game.id) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(game.system.name)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold))
                    }
                    .font(Theme.mono(11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(game.system.gradient, in: Capsule())
                }
                .accessibilityLabel("System: \(game.system.name)")
            }
            Spacer(minLength: 0)
            Button {
                session.setInclude(!game.include, for: game.id)
            } label: {
                Image(systemName: game.include && !game.isDuplicate ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 26))
                    .foregroundStyle(game.include && !game.isDuplicate ? Theme.v : .white.opacity(0.4))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .disabled(game.isDuplicate)
            .accessibilityLabel(game.include ? "Included" : "Not included")
        }
        .padding(10)
        .contentCard(cornerRadius: 20)
        .opacity(game.isDuplicate ? 0.6 : 1)
    }

    private var cover: some View {
        ZStack {
            game.system.gradient
            if let image = game.cover {
                Image(uiImage: image).resizable().scaledToFill()
            } else if game.coverState == .searching {
                ProgressView().tint(.white)
            } else {
                Text(game.system.tag).font(Theme.mono(11, weight: .bold)).foregroundStyle(.white)
            }
        }
        .frame(width: 62, height: 78)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityHidden(true)
    }
}
