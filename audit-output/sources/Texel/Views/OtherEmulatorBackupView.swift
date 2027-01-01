import SwiftUI

/// "Import from another emulator": the player picks the backup or sync folder another emulator app keeps (often in
/// iCloud Drive, Dropbox or Google Drive), or just one or a few files from it, sees what can come over, then imports it
/// (`OtherEmulatorBackupImport`).
struct OtherEmulatorBackupButton: View {
    var prominent = false
    @State private var picking = false
    /// Files' picker can't reliably offer a folder and files in one sheet with multiple selection, so the player says
    /// which first: the whole folder, or one or more files from it.
    @State private var pickingFiles = false
    @State private var picked: Picked?
    private var center: BackupImportCenter { .shared }

    private struct Picked: Identifiable {
        let id = UUID()
        /// The picked folder or files, or the import that is already running.
        var urls: [URL] = []
        var run: OtherEmulatorBackupImport?
    }

    var body: some View {
        // The row changes only while the sheet is closed: the sheet and Files' picker hang from this one place.
        Group {
            if let run = center.run, picked == nil { runningRow(run) } else { picker }
        }
        // The whole folder, or one or more of its files.
        .texelFileImporter(isPresented: $picking, allowedContentTypes: pickingFiles ? [.item] : [.folder],
                           allowsMultipleSelection: pickingFiles) { result in
            if case .success(let urls) = result, !urls.isEmpty { picked = Picked(urls: urls) }
        }
        .sheet(item: $picked) { picked in
            Group { OtherEmulatorBackupView(urls: picked.urls, existing: picked.run) }.texelEnvironment()
        }
        #if DEBUG
        // Test hook: `-importBackupFolder <path>` opens the import for that folder, `-importBackupFiles <path>|<path>…` for
        // those files; `-confirmBackupImport` starts it.
        .task {
            let arguments = ProcessInfo.processInfo.arguments
            guard picked == nil else { return }
            var urls: [URL] = []
            if let at = arguments.firstIndex(of: "-importBackupFolder"), at + 1 < arguments.count {
                urls = [URL(fileURLWithPath: arguments[at + 1])]
            } else if let at = arguments.firstIndex(of: "-importBackupFiles"), at + 1 < arguments.count {
                urls = arguments[at + 1].split(separator: "|").map { URL(fileURLWithPath: String($0)) }
            }
            guard !urls.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(800))
            picked = Picked(urls: urls)
        }
        #endif
    }

    /// The screen was closed while it was working: this row shows how it goes and opens it again.
    private func runningRow(_ run: OtherEmulatorBackupImport) -> some View {
        Button { picked = Picked(run: run) } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Import from another emulator")
                    Text(Self.status(of: run)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            } icon: {
                Image(systemName: "arrow.down.doc")
            }
        }
        .accessibilityIdentifier("otherEmulator.import.running")
    }

    private static func status(of run: OtherEmulatorBackupImport) -> String {
        switch run.phase {
        case .scanning: "Reading the folder".localized
        case .downloading: String(format: "Downloading from iCloud Drive: %lld of %lld".localized, run.done, run.total)
        case .importing: String(format: "%lld of %lld items".localized, run.done, run.total)
        case .ready: "Ready to import".localized
        case .finished: (run.stopped ? "Stopped" : "Imported").localized
        case .stalled, .interrupted, .failed: "Stopped".localized
        }
    }

    private var picker: some View {
        Menu {
            Button { pickingFiles = false; picking = true } label: { Label("Choose a folder", systemImage: "folder") }
                .accessibilityIdentifier("otherEmulator.import.folder")
            Button { pickingFiles = true; picking = true } label: { Label("Choose files", systemImage: "doc.on.doc") }
                .accessibilityIdentifier("otherEmulator.import.files")
        } label: {
            Label("Import from another emulator", systemImage: "arrow.down.doc")
        }
        .accessibilityIdentifier("otherEmulator.import")
        // A controller can't open the menu: A shows the same two choices as Texel's controller menu.
        .padFormOptions {
            PadOptionsMenu(title: "Import from another emulator".localized, options: [
                PadOption(title: "Choose a folder", systemImage: "folder") { pickingFiles = false; picking = true },
                PadOption(title: "Choose files", systemImage: "doc.on.doc") { pickingFiles = true; picking = true },
            ])
        }
    }
}

struct OtherEmulatorBackupView: View {
    /// The picked folder, or the picked files.
    let urls: [URL]
    /// The import already running, when its screen opens again.
    var existing: OtherEmulatorBackupImport?
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library
    @Environment(SkinStore.self) private var skins
    @Environment(ProStore.self) private var pro
    @Environment(CloudSync.self) private var sync
    @State private var run: OtherEmulatorBackupImport?
    /// A picked save state on its way to the single save-state import, which asks for its game.
    @State private var stateFile: PendingSaveState?

    var body: some View {
        NavigationStack {
            List {
                if let run {
                    switch run.phase {
                    case .scanning:
                        hero(.folder, of: run, title: "Reading the folder".localized, count: "%lld of %lld files")
                    case .downloading:
                        hero(.cloud, of: run, title: "Downloading from iCloud Drive".localized, count: "%lld of %lld files")
                            .accessibilityIdentifier("otherEmulator.downloading")
                        Section {
                            Button("Cancel", role: .cancel) {
                                run.cancel()
                                BackupImportCenter.shared.end(run)
                                dismiss()
                            }
                        } footer: {
                            if BackgroundWork.keepsRunningInBackground {
                                Text("Some of the folder’s files are only in iCloud Drive, so Texel downloads them first. Large games come last and can take a few minutes each. You can close this screen or leave Texel; come back to import them.")
                            } else {
                                Text("Some of the folder’s files are only in iCloud Drive. Texel brings them to this device before reading them; keep Texel open.")
                            }
                        }
                    case .stalled:
                        Section {
                            Text("Some files are still in iCloud Drive. Keep Texel open, or download the folder in Files, then try again.")
                            Button("Try again") { run.scan(library: library) }
                                .accessibilityIdentifier("otherEmulator.retry")
                            Button("Import what’s here") { run.scan(library: library, waitForDownloads: false) }
                                .accessibilityIdentifier("otherEmulator.importAvailable")
                        }
                    case .interrupted:
                        Section {
                            Text("Stopped before the end. Files already downloaded stay on this device.")
                            Button("Try again") { run.scan(library: library) }
                                .accessibilityIdentifier("otherEmulator.retry")
                        }
                    case .failed(let why):
                        Text(why)
                    case .ready:
                        if let inventory = run.inventory { summary(inventory, run: run) }
                    case .importing:
                        hero(.gamepad, of: run, title: "Bringing your games and saves over".localized, count: "%lld of %lld items")
                        Section {
                            Button("Stop", role: .destructive) { run.cancel() }
                                .accessibilityIdentifier("otherEmulator.stop")
                        } footer: {
                            VStack(alignment: .leading, spacing: 8) {
                                if BackgroundWork.keepsRunningInBackground {
                                    Text("You can close this screen or leave Texel while this runs. Its progress shows on the Lock Screen.")
                                } else {
                                    Text("You can close this screen, but keep Texel open until this finishes.")
                                }
                                Text("Stopping keeps what is already in. Run the import again later to bring the rest; nothing is added twice.")
                            }
                        }
                    case .finished:
                        results(run)
                    }
                }
            }
            .navigationTitle("Import from another emulator")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    // Work that is going on carries on after this.
                    Button(run?.isWorking == true ? "Close" : "Done") { dismiss() }
                        .accessibilityIdentifier("otherEmulator.done")
                }
            }
            .task {
                guard run == nil else { return }
                if let existing { run = existing; return }
                var downloader = BackupDownloader.iCloud
                #if DEBUG
                // `-fakeBackupDownload <seconds per file>`: acts as if every file were still in iCloud Drive (simulator).
                let arguments = ProcessInfo.processInfo.arguments
                if let at = arguments.firstIndex(of: "-fakeBackupDownload"), at + 1 < arguments.count, let seconds = Double(arguments[at + 1]) {
                    downloader = .simulated(secondsPerFile: seconds)
                }
                #endif
                let started = OtherEmulatorBackupImport(urls: urls, downloader: downloader)
                run = started
                BackupImportCenter.shared.keep(started)
                started.scan(library: library)
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-confirmBackupImport") {
                    while started.phase == .scanning || started.phase == .downloading { try? await Task.sleep(for: .milliseconds(200)) }
                    started.includeDSSystemFiles = ProcessInfo.processInfo.arguments.contains("-backupDSSystemFiles")
                    started.start(library: library, skins: skins, isPro: pro.isPro, isPlaying: { [sync] in sync.isPlaying })
                    // `-stopBackupImportAfter <seconds>` presses Stop partway through.
                    let arguments = ProcessInfo.processInfo.arguments
                    if let at = arguments.firstIndex(of: "-stopBackupImportAfter"), at + 1 < arguments.count, let seconds = Double(arguments[at + 1]) {
                        try? await Task.sleep(for: .seconds(seconds))
                        started.cancel()
                    }
                }
                #endif
            }
            .onDisappear { if let run { BackupImportCenter.shared.screenClosed(run) } }
            .sheet(item: $stateFile) { file in Group { OtherEmulatorStateSheet(file: file) }.texelEnvironment() }
            .onChange(of: run?.phase) { _, phase in
                // One save state picked on its own: straight to choosing its game.
                guard phase == .ready, let inventory = run?.inventory, inventory.pickedStates.count == 1, !inventory.hasWork else { return }
                openState(inventory.pickedStates[0])
            }
        }
    }

    /// The pixel picture for the step under way, lit as far as the step has got, with its name and count.
    private func hero(_ picture: PixelProgressArt.Picture, of run: OtherEmulatorBackupImport, title: String, count: String) -> some View {
        Section {
            PixelProgressHero(
                picture: picture,
                fraction: run.total > 0 ? Double(run.done) / Double(run.total) : nil,
                title: title,
                detail: run.total > 0 ? String(format: count.localized, run.done, run.total) : nil)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets())
        }
    }

    // MARK: Before the import

    @ViewBuilder private func summary(_ inventory: BackupInventory, run: OtherEmulatorBackupImport) -> some View {
        if inventory.stillInCloud > 0 {
            Section {
                ForEach(inventory.unreadable, id: \.self) { Text($0).font(.footnote).lineLimit(2).truncationMode(.middle) }
                Button("Try again") { run.scan(library: library) }
                    .accessibilityIdentifier("otherEmulator.retry")
            } header: {
                Text(String.localizedStringWithFormat("%lld files are still in iCloud Drive".localized, inventory.stillInCloud))
            } footer: {
                Text("They stay behind for now; everything else comes over. Try again to download them, or import now and run the import again later: nothing is added twice.")
            }
            .accessibilityIdentifier("otherEmulator.stillInCloud")
        }
        if inventory.isPicked { pickedChoices(inventory, run: run) }
        if !inventory.systems.isEmpty || !inventory.skins.isEmpty {
        Section {
            ForEach(inventory.systems) { system in
                consoleSummary(system, inventory)
            }
            if !inventory.skins.isEmpty {
                LabeledContent("Controller skins", value: "\(inventory.skins.count)")
            }
        } header: {
            Text("What comes over")
        } footer: {
            Text("Games already in your library aren’t added again; their saves go to the game you have. A save never replaces a newer one Texel already has.")
        }
        }
        let blocked = inventory.states.filter { if case .cannotLoad = $0.verdict { true } else { false } }
        if !blocked.isEmpty {
            // One row a game: dozens of states of the same game read as a wall of errors.
            let groups = Dictionary(grouping: blocked, by: \.gameSHA1).values
                .map { $0.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) } }
                .sorted { $0[0].gameTitle.localizedStandardCompare($1[0].gameTitle) == .orderedAscending }
            Section {
                ForEach(groups, id: \.first!.id) { states in
                    let newest = states[0]
                    HStack(spacing: 12) {
                        StateThumbnail(url: newest.thumbnail)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(newest.gameTitle).lineLimit(2)
                            if case .cannotLoad(let why) = newest.verdict {
                                Text(String.localizedStringWithFormat("%lld save states".localized, states.count) + " · " + why).font(.caption).foregroundStyle(.secondary)
                            }
                            // From the game's own save file, or taken out of its newest state.
                            if inventory.saves.contains(where: { $0.gameSHA1 == newest.gameSHA1 && $0.verdict == .willImport }) {
                                Label("Your in-game save for this game comes over.", systemImage: "checkmark.circle.fill")
                                    .font(.caption).foregroundStyle(.green)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            } header: {
                Text(String(format: "Save states Texel can’t load (%lld)".localized, blocked.count))
            } footer: {
                Text("A save state can only be loaded by the engine that made it, and Texel uses different engines for these, so they stay in the other app’s folder. For Game Boy, Game Boy Advance and Super Nintendo games with no separate save, Texel takes the game’s own save out of the newest state: you continue from the last time you saved inside the game.")
            }
            .accessibilityIdentifier("otherEmulator.blockedStates")
        }
        let orphanSaves = inventory.isPicked ? 0 : inventory.saves.filter { $0.verdict == .noGame }.count
        let orphanStates = inventory.states.filter { $0.verdict == .noGame }.count
        if orphanSaves + orphanStates > 0 || !inventory.leftOut.isEmpty || !inventory.dsSystemFiles.isEmpty {
            Section {
                if orphanSaves + orphanStates > 0 {
                    Text(String(format: "%lld saves and states belong to games that are neither in the folder nor in your library, so they stay behind.".localized, orphanSaves + orphanStates))
                }
                if inventory.leftOut["mappings"] != nil || inventory.leftOut["cheats"] != nil {
                    Text("Controller mappings and cheats stay behind: set them up again in Texel.")
                }
                if inventory.leftOut["clock"] != nil {
                    Text("Game clock data stays behind; games with a clock ask for the time again.")
                }
                if !inventory.dsSystemFiles.isEmpty {
                    Toggle("Also add the DS BIOS and firmware", isOn: Binding(get: { run.includeDSSystemFiles }, set: { run.includeDSSystemFiles = $0 }))
                }
            } header: {
                Text("Not included")
            } footer: {
                if !inventory.dsSystemFiles.isEmpty {
                    Text("Optional: Texel includes a free replacement. The originals help a few games.")
                }
            }
        }
        if inventory.stillInCloud == 0 { unreadableSection(inventory) }
        if !inventory.pickNotes.isEmpty {
            Section("Not included") {
                ForEach(inventory.pickNotes.indices, id: \.self) { index in
                    let note = inventory.pickNotes[index]
                    VStack(alignment: .leading, spacing: 2) {
                        Text(note.file).font(.footnote).lineLimit(1).truncationMode(.middle)
                        Text(note.why).font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .accessibilityIdentifier("otherEmulator.pickNotes")
        }
        if inventory.hasWork {
            Section {
                Button {
                    run.start(library: library, skins: skins, isPro: pro.isPro, isPlaying: { [sync] in sync.isPlaying })
                } label: {
                    Text("Import").frame(maxWidth: .infinity)
                }
                .disabled(sync.isPlaying || inventory.needsChoices)
                .accessibilityIdentifier("otherEmulator.start")
            } footer: {
                if sync.isPlaying { Text("Close the game first, then import.") }
            }
        }
    }

    // MARK: Files picked one by one

    /// What Texel can't tell from picked files alone: a game's console or title, a save's game, a state's game.
    @ViewBuilder private func pickedChoices(_ inventory: BackupInventory, run: OtherEmulatorBackupImport) -> some View {
        ForEach(inventory.games.filter { $0.existing == nil && ($0.needsSystem || $0.needsTitle) }) { game in
            Section {
                if game.needsSystem {
                    Picker("Console", selection: Binding<GameSystem?>(
                        get: { game.systemChosen ? game.system : nil },
                        set: { if let system = $0 { run.setSystem(system, forGame: game.sha1) } })) {
                        if !game.systemChosen { Text("Choose").tag(GameSystem?.none) }
                        ForEach(CartridgeHeader.consoles) { Text($0.name).tag(GameSystem?.some($0)) }
                    }
                    .accessibilityIdentifier("otherEmulator.console")
                }
                if game.needsTitle {
                    TextField("Title", text: Binding(get: { game.title }, set: { run.setTitle($0, forGame: game.sha1) }))
                        .accessibilityIdentifier("otherEmulator.title")
                }
            } header: {
                Text(game.rom.lastPathComponent).lineLimit(1).truncationMode(.middle)
            } footer: {
                Text("Texel couldn’t tell this game’s console or title from its file. Choose them before importing.")
            }
        }
        let saves = inventory.saves.filter { !$0.fromState && ($0.verdict == .noGame || $0.chosenGame != nil) }
        if !saves.isEmpty {
            let candidates = library.games.filter { CartridgeHeader.consoles.contains($0.system) && !$0.isDemo }
                .sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
            Section {
                ForEach(saves) { save in
                    Picker(selection: Binding<UUID?>(
                        get: { save.chosenGame?.id },
                        set: { id in run.chooseGame(candidates.first { $0.id == id }, forSave: save.id) })) {
                        Text("Choose").tag(UUID?.none)
                        ForEach(candidates) { Text($0.displayTitle).tag(UUID?.some($0.id)) }
                    } label: {
                        Text(save.blob?.lastPathComponent ?? save.id).font(.footnote).lineLimit(1).truncationMode(.middle)
                    }
                    .accessibilityIdentifier("otherEmulator.saveGame")
                }
            } header: {
                Text("Which game is it from?")
            } footer: {
                Text("Texel didn’t find this save’s game in your library. Choose it, or add the game first.")
            }
        }
        if !inventory.pickedStates.isEmpty {
            Section {
                ForEach(inventory.pickedStates, id: \.self) { url in
                    Button { openState(url) } label: {
                        Label(url.lastPathComponent, systemImage: "doc").lineLimit(1).truncationMode(.middle)
                    }
                    .accessibilityIdentifier("otherEmulator.pickedState")
                }
            } header: {
                Text("Save states")
            } footer: {
                Text("A save state doesn’t say which game it belongs to: tap it to choose the game.")
            }
        }
    }

    private func openState(_ url: URL) {
        Task {
            let file = await Task.detached(priority: .userInitiated) { try? PendingSaveState.load(url) }.value
            stateFile = file
        }
    }

    private func consoleSummary(_ system: GameSystem, _ inventory: BackupInventory) -> some View {
        let games = inventory.games.filter { $0.system == system }
        let already = games.filter { $0.existing != nil }.count
        let saves = inventory.saves.filter { $0.system == system && $0.verdict == .willImport }.count
        let states = inventory.states.filter { $0.system == system && $0.verdict == .willImport }.count
        var parts = [String.localizedStringWithFormat("%lld games".localized, games.count)]
        if already > 0 { parts.append(String(format: "%lld already in your library".localized, already)) }
        parts.append(String.localizedStringWithFormat("%lld in-game saves".localized, saves))
        if states > 0 { parts.append(String.localizedStringWithFormat("%lld save states".localized, states)) }
        return VStack(alignment: .leading, spacing: 2) {
            Text(system.name)
            Text(ListFormatter.localizedString(byJoining: parts)).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: After the import

    @ViewBuilder private func results(_ run: OtherEmulatorBackupImport) -> some View {
        Section {
            ForEach(GameSystem.allCases.filter { run.tallies[$0] != nil }) { system in
                let tally = run.tallies[system]!
                VStack(alignment: .leading, spacing: 2) {
                    Text(system.name)
                    Text(resultLine(tally)).font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            if run.skinsImported + run.skinsAlready > 0 {
                LabeledContent("Controller skins", value: "\(run.skinsImported + run.skinsAlready)")
            }
            if let note = run.dsSystemFilesNote { Text(note) }
        } header: {
            Text(run.stopped ? "Stopped" : "Imported" as LocalizedStringKey)
        } footer: {
            if run.stopped { Text("Stopping keeps what is already in. Run the import again later to bring the rest; nothing is added twice.") }
        }
        if !run.problems.isEmpty {
            Section("Didn’t come over") {
                ForEach(run.problems, id: \.self) { Text($0).font(.footnote) }
            }
        }
        if let inventory = run.inventory { unreadableSection(inventory) }
    }

    /// The folder's files that couldn't be read: they stay behind, everything else comes over.
    @ViewBuilder private func unreadableSection(_ inventory: BackupInventory) -> some View {
        if !inventory.unreadable.isEmpty {
            Section {
                ForEach(inventory.unreadable, id: \.self) { Text($0).font(.footnote).lineLimit(2).truncationMode(.middle) }
            } header: {
                Text(String(format: "%lld files couldn’t be read".localized, inventory.unreadable.count))
            } footer: {
                Text("They stay behind; everything else comes over. Download them in Files, then import again: nothing is added twice.")
            }
            .accessibilityIdentifier("otherEmulator.unreadable")
        }
    }

    private func resultLine(_ tally: OtherEmulatorBackupImport.Tally) -> String {
        var parts: [String] = []
        parts.append(String.localizedStringWithFormat("%lld games added".localized, tally.gamesAdded))
        if tally.gamesAlready > 0 { parts.append(String(format: "%lld already in your library".localized, tally.gamesAlready)) }
        parts.append(String.localizedStringWithFormat("%lld in-game saves".localized, tally.savesImported + tally.savesAlready))
        if tally.savesKeptNewer > 0 { parts.append(String(format: "%lld newer saves kept".localized, tally.savesKeptNewer)) }
        if tally.statesImported + tally.statesAlready > 0 { parts.append(String.localizedStringWithFormat("%lld save states".localized, tally.statesImported + tally.statesAlready)) }
        if tally.statesUnloadable > 0 { parts.append(String.localizedStringWithFormat("%lld states Texel can’t load".localized, tally.statesUnloadable)) }
        let failed = tally.gamesFailed + tally.savesFailed + tally.statesFailed
        if failed > 0 { parts.append(String(format: "%lld didn’t come over".localized, failed)) }
        return ListFormatter.localizedString(byJoining: parts)
    }
}

/// A save state's picture from the other app, small.
private struct StateThumbnail: View {
    let url: URL?
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() } else { Color.white.opacity(0.08) }
        }
        .frame(width: 64, height: 48)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
        .task(id: url) {
            guard let url else { return }
            image = await Task.detached(priority: .utility) {
                BackupFolderFiles.data(url).flatMap { UIImage(data: $0)?.preparingThumbnail(of: CGSize(width: 192, height: 144)) }
            }.value
        }
    }
}
