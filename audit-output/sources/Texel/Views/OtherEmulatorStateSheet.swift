import SwiftUI

/// A save state from another emulator (`OtherEmulatorState`): says what it is, asks which game it belongs to (a state
/// doesn't say), and then adds it as a save slot or, from a different engine, uses the game's own save inside it.
struct OtherEmulatorStateSheet: View {
    let file: PendingSaveState
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library
    @Environment(ProStore.self) private var pro
    @Environment(CloudSync.self) private var sync
    @State private var state: OtherEmulatorState?
    @State private var read = false
    @State private var gameID: UUID?
    @State private var pendingSave: Data?
    @State private var confirmReplace = false
    @State private var showPaywall = false
    @State private var busy = false
    @State private var message: String?
    @State private var done = false

    private var games: [Game] {
        guard let state else { return [] }
        return library.games.filter { state.engine.systems.contains($0.system) && !$0.isDemo }
            .sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
    }

    private var chosenGame: Game? { games.first { $0.id == gameID } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(file.fileName, systemImage: "doc").lineLimit(1).truncationMode(.middle)
                    if read { Text(summary).font(.subheadline) } else { ProgressView() }
                }
                if let state, usable(state) {
                    Section {
                        if games.isEmpty {
                            Text(String(format: "No %@ games in your library. Add the game first, then open this file again.".localized,
                                        OtherEmulatorStateImport.systemNames(state.engine)))
                                .foregroundStyle(.secondary)
                        }
                        ForEach(games) { game in
                            Button {
                                gameID = game.id
                                message = nil
                            } label: {
                                HStack {
                                    Text(game.displayTitle).foregroundStyle(.primary)
                                    Spacer()
                                    if game.id == gameID { Image(systemName: "checkmark").foregroundStyle(Theme.brand) }
                                }
                                .contentShape(Rectangle())
                            }
                            .accessibilityAddTraits(game.id == gameID ? .isSelected : [])
                            .accessibilityIdentifier("saveState.game.\(game.displayTitle)")
                        }
                    } header: {
                        Text("Which game is it from?")
                    } footer: {
                        Text("A save state doesn’t say which game it belongs to.")
                    }
                    if !games.isEmpty, !done {
                        Section {
                            Button(actionTitle(state)) { Task { await start() } }
                                .disabled(chosenGame == nil || busy)
                                .accessibilityIdentifier("saveState.import")
                        }
                    }
                }
                if busy { ProgressView() }
                if let message {
                    Text(message).font(.footnote).accessibilityIdentifier("saveState.message")
                }
            }
            .navigationTitle("Save state from another emulator")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await readFile() }
            .confirmationDialog(String(format: "Replace the in-game save of “%@”?".localized, chosenGame?.displayTitle ?? ""),
                                isPresented: $confirmReplace, titleVisibility: .visible) {
                Button("Replace", role: .destructive) { Task { await replaceSave() } }
                Button("Cancel", role: .cancel) { pendingSave = nil }
            } message: {
                Text("The game’s current in-game save is replaced by the one in this file. This can’t be undone.")
            }
            .sheet(isPresented: $showPaywall) { Group { PaywallView(highlight: .saveStates) }.texelEnvironment() }
        }
    }

    /// The file can lead somewhere: a state Texel loads, or a save inside it.
    private func usable(_ state: OtherEmulatorState) -> Bool {
        switch state.content {
        case .state, .inGameSave: true
        case .otherVersion, .otherLayout, .nothingToTake, .damaged: false
        }
    }

    private func actionTitle(_ state: OtherEmulatorState) -> LocalizedStringKey {
        if case .state = state.content { return "Import into a new slot" }
        return "Use as the in-game save"
    }

    /// What Texel found and what it can do, in a sentence or two.
    private var summary: String {
        guard let state else { return "This file isn’t a save state Texel recognizes.".localized }
        let what = String(format: "A save state for %@, made with %@.".localized, OtherEmulatorStateImport.systemNames(state.engine), state.engine.name)
        let next: String
        switch state.content {
        case .state:
            next = "Texel uses the same engine for this console, so the state opens as a new save slot.".localized
        case .inGameSave:
            next = "Texel uses a different engine, so it can’t open this moment of play. It can use the game’s own save inside it instead: your progress as of the last time you saved in the game.".localized
        case .otherVersion(let found):
            next = String(format: "It comes from version %@ of the engine, which Texel’s engine can’t read.".localized, found)
        case .otherLayout:
            next = String(format: "This state comes from a different build of %@ that lays its states out differently, so Texel’s engine can’t load it.".localized, state.engine.name)
        case .nothingToTake:
            next = String(format: "Texel plays %@ games with a different engine, and this kind of state keeps no separate copy of the game’s own save. In the other app, export the game’s save file (.sav or .srm) and import it here under In-game save.".localized, OtherEmulatorStateImport.systemNames(state.engine))
        case .damaged:
            next = "This save state is damaged or incomplete. Export it again from the other app.".localized
        }
        return what + " " + next
    }

    private func readFile() async {
        guard !read else { return }
        let data = file.data
        state = await Task.detached(priority: .userInitiated) { OtherEmulatorState.read(data) }.value
        read = true
        if let preferred = file.preferredGameID, games.contains(where: { $0.id == preferred }) { gameID = preferred }
        else if games.count == 1 { gameID = games.first?.id }
        #if DEBUG
        // Test hook: `-saveStateGame <title>` picks that game and `-confirmSaveStateImport` imports without the dialogs.
        let arguments = ProcessInfo.processInfo.arguments
        if let at = arguments.firstIndex(of: "-saveStateGame"), at + 1 < arguments.count {
            gameID = games.first { $0.displayTitle.localizedCaseInsensitiveContains(arguments[at + 1]) }?.id ?? gameID
        }
        NSLog("texel-test save state read %@: %@", file.fileName, summary)
        if arguments.contains("-confirmSaveStateImport"), chosenGame != nil {
            await start()
            if pendingSave != nil { confirmReplace = false; await replaceSave() }
            NSLog("texel-test save state import: %@", message ?? "no message")
        }
        #endif
    }

    private func start() async {
        guard let state, let game = chosenGame else { return }
        message = nil
        // The engine writes the in-game save and states while a game runs.
        if sync.isPlaying { message = "Close the game first, then import.".localized; return }
        let file = library.fileURL(for: game)
        busy = true
        let plan = await Task.detached(priority: .userInitiated) {
            OtherEmulatorStateImport.plan(state, for: game, romHeader: OtherEmulatorStateImport.romHeader(of: file))
        }.value
        busy = false
        switch plan {
        case .refuse(let why):
            message = why
        case .replaceInGameSave(let save):
            if FileManager.default.fileExists(atPath: SaveStateStore.batterySaveURL(for: game.id).path) {
                pendingSave = save
                confirmReplace = true
            } else {
                pendingSave = save
                await replaceSave()
            }
        case .newSlot(let data):
            if let slot = await Task.detached(priority: .userInitiated, operation: { OtherEmulatorStateImport.slot(holding: data, gameID: game.id) }).value {
                message = String(format: "This save state is already in slot %lld of “%@”.".localized, slot, game.displayTitle)
                done = true
                return
            }
            guard pro.isPro || SaveStateStore.slots(for: game.id).count < ProStore.freeSaveSlots else { showPaywall = true; return }
            busy = true
            defer { busy = false }
            do {
                let slot = try await Task.detached(priority: .userInitiated) { try OtherEmulatorStateImport.addSlot(data, gameID: game.id) }.value
                message = String(format: "Imported into slot %lld of “%@”.".localized, slot, game.displayTitle)
                done = true
            } catch { message = error.localizedDescription }
        }
    }

    private func replaceSave() async {
        guard let save = pendingSave, let game = chosenGame else { return }
        pendingSave = nil
        if sync.isPlaying { message = "Close the game first, then import.".localized; return }
        busy = true
        defer { busy = false }
        do {
            try await Task.detached(priority: .userInitiated) { try OtherEmulatorStateImport.replaceInGameSave(save, gameID: game.id) }.value
            message = String(format: "In-game save of “%@” replaced. Start the game and load your save in it to continue.".localized, game.displayTitle)
            done = true
        } catch { message = error.localizedDescription }
    }
}
