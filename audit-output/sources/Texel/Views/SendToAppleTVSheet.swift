import SwiftUI

/// iPhone/iPad sheet for discovering an Apple TV over Bonjour, pairing with the 6-digit code
/// shown on the TV, and transferring games or the player's own system files over AES-256-GCM.
struct SendToAppleTVSheet: View {
    enum Mode {
        case fixedGames([Game])
        case multiSelectGames
        case systemFiles
    }

    let mode: Mode

    @Environment(LibraryStore.self) private var library
    @Environment(ProStore.self) private var pro
    @Environment(\.dismiss) private var dismiss

    @State private var sender = TVTransferSender()
    @State private var selectedGameIDs: Set<Game.ID> = []
    @State private var selectedSystemFiles: Set<String> = []
    @State private var installedSystemFiles: [(relativePath: String, title: String, url: URL)] = []
    @State private var confirmedOwnFiles = false
    @State private var selectedTV: DiscoveredAppleTV?
    @State private var pairingTV: DiscoveredAppleTV?
    @State private var pairingCodeInput = ""
    @State private var pairingError: String?
    @State private var isPairing = false
    @State private var completedMessage: String?
    @State private var replaceExisting = false
    /// The number to compare with the Apple TV while a pairing waits for the person's answer.
    @State private var verificationCode: String?
    @State private var matchPrompt = TVMatchPrompt()
    /// Send Everything and Select All are Texel Pro (Apple TV extras); picking games one by one is free.
    @State private var showPaywall = false

    init(games: [Game]) {
        if games.isEmpty {
            self.mode = .multiSelectGames
        } else {
            self.mode = .fixedGames(games)
        }
    }

    init(mode: Mode) {
        self.mode = mode
    }

    private var sendableGames: [Game] {
        switch mode {
        case .fixedGames(let games):
            return games
        case .multiSelectGames:
            return library.games.filter { !$0.isDemo && selectedGameIDs.contains($0.id) }
        case .systemFiles:
            return []
        }
    }

    private var canStartTransfer: Bool {
        guard selectedTV != nil, !sender.isTransferring else { return false }
        switch mode {
        case .fixedGames(let games):
            return !games.isEmpty
        case .multiSelectGames:
            return !selectedGameIDs.isEmpty
        case .systemFiles:
            return !selectedSystemFiles.isEmpty && confirmedOwnFiles
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if case .multiSelectGames = mode {
                    sendEverythingSection
                    multiSelectGamesSection
                }

                if case .systemFiles = mode {
                    systemFilesSection
                }

                appleTVSection

                if let tv = selectedTV {
                    transferActionSection(for: tv)
                }

                if let completedMessage {
                    Section {
                        Label(completedMessage, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Theme.v)
                    }
                }

                if let error = sender.errorMessage {
                    Section {
                        Text(error)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Send to Apple TV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                sender.startSearching()
                if case .systemFiles = mode {
                    loadInstalledSystemFiles()
                }
            }
            .onDisappear {
                sender.stopSearching()
            }
            .sheet(item: $pairingTV) { tv in
                pairingSheet(for: tv)
            }
            .sheet(isPresented: $showPaywall) { Group { PaywallView(highlight: .appleTV) }.texelEnvironment() }
        }
    }

    // MARK: - Multi-select Games

    private var multiSelectGamesSection: some View {
        let candidates = library.games.filter { !$0.isDemo }
        return Section {
            if candidates.isEmpty {
                Text("No games in your library yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(candidates) { game in
                    let isSelected = selectedGameIDs.contains(game.id)
                    Button {
                        if isSelected { selectedGameIDs.remove(game.id) }
                        else { selectedGameIDs.insert(game.id) }
                    } label: {
                        HStack {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isSelected ? Theme.v : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(game.title)
                                    .foregroundStyle(.primary)
                                Text("\(game.system.name) · \(game.sizeText)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                    }
                }
            }
        } header: {
            HStack {
                Text("Games")
                Spacer()
                if !candidates.isEmpty {
                    Button(selectedGameIDs.count == candidates.count ? "Deselect All" : "Select All") {
                        if selectedGameIDs.count == candidates.count {
                            selectedGameIDs.removeAll()
                        } else if pro.isPro {
                            selectedGameIDs = Set(candidates.map(\.id))
                        } else {
                            showPaywall = true
                        }
                    }
                    .font(.caption)
                }
            }
        }
    }

    // MARK: - Send Everything (Texel Pro)

    /// The whole library, each game with its saves, in one step. Pro on iPhone and Apple TV alike.
    private var sendEverythingSection: some View {
        let everything = library.games.filter { !$0.isDemo }
        return Section {
            Button {
                guard pro.isPro else { showPaywall = true; return }
                guard let tv = selectedTV else { return }
                selectedGameIDs = Set(everything.map(\.id))
                startTransfer(to: tv)
            } label: {
                HStack {
                    Label(pro.isPro ? "Send Everything" : "Send Everything (Texel Pro)", systemImage: "square.stack.3d.up.fill")
                    Spacer()
                    Text(String(format: "Games: %lld".localized, everything.count))
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(everything.isEmpty || sender.isTransferring || (pro.isPro && selectedTV == nil))
        } footer: {
            Text(pro.isPro && selectedTV == nil
                 ? "Choose your Apple TV below, then send your whole library with its saves in one step."
                 : "Sends every game in your library with its saves, in one step. Choosing games one by one is free.")
        }
    }

    // MARK: - System Files (BIOS)

    private var systemFilesSection: some View {
        Group {
            Section {
                if installedSystemFiles.isEmpty {
                    Text("No system files installed on this device yet. Add your own console system files first.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(installedSystemFiles, id: \.relativePath) { item in
                        let checked = selectedSystemFiles.contains(item.relativePath)
                        Button {
                            if checked { selectedSystemFiles.remove(item.relativePath) }
                            else { selectedSystemFiles.insert(item.relativePath) }
                        } label: {
                            HStack {
                                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(checked ? Theme.v : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .foregroundStyle(.primary)
                                    Text(item.relativePath)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("System Files")
            } footer: {
                Text("Only BIOS files for consoles Apple TV plays are listed. Saves, keys and firmware stay on this device. Texel never downloads system files; these are copied over your local Wi-Fi.")
            }

            if !installedSystemFiles.isEmpty {
                Section {
                    Toggle("Replace files already on Apple TV", isOn: $replaceExisting)
                } footer: {
                    Text("When this is off, files the Apple TV already has are kept.")
                }
                Section {
                    Toggle("I am copying my own system files to my Apple TV", isOn: $confirmedOwnFiles)
                } footer: {
                    Text("Confirm that these system files came from consoles you own before copying them.")
                }
            }
        }
    }

    /// Lists only the BIOS files Apple TV accepts (`TVTransfer.transferableSystemFiles`), never the rest of
    /// `System/`, which holds saves, memory cards, licences and logs.
    private func loadInstalledSystemFiles() {
        let fm = FileManager.default
        let systemRoot = TVStorage.supportDirectory.appendingPathComponent("System", isDirectory: true)
        installedSystemFiles = TVTransfer.transferableSystemFiles.sorted().compactMap { path in
            let url = systemRoot.appendingPathComponent(path)
            guard fm.fileExists(atPath: url.path) else { return nil }
            return (relativePath: path, title: url.lastPathComponent, url: url)
        }
        selectedSystemFiles = Set(installedSystemFiles.map(\.relativePath))
    }

    // MARK: - Apple TV Discovery

    private var appleTVSection: some View {
        Section {
            if sender.discoveredTVs.isEmpty {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Looking for Apple TV on your Wi-Fi…")
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(sender.discoveredTVs) { tv in
                    let paired = sender.isPaired(with: tv)
                    let isChosen = selectedTV?.id == tv.id
                    Button {
                        if paired {
                            selectedTV = tv
                        } else {
                            pairingCodeInput = ""
                            pairingError = nil
                            pairingTV = tv
                        }
                    } label: {
                        HStack {
                            Image(systemName: "appletv.fill")
                                .foregroundStyle(isChosen ? Theme.v : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tv.name)
                                    .foregroundStyle(.primary)
                                Text(paired ? "Paired · Encrypted" : "Tap to pair with code")
                                    .font(.caption)
                                    .foregroundStyle(paired ? Theme.v : .secondary)
                            }
                            Spacer()
                            if isChosen {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Theme.v)
                            }
                        }
                    }
                }
            }
        } header: {
            Text("Apple TV")
        } footer: {
            Text("Open Texel on your Apple TV on the same Wi-Fi network. Transfers are encrypted and only accepted from paired devices.")
        }
    }

    // MARK: - Transfer Action

    private func transferActionSection(for tv: DiscoveredAppleTV) -> some View {
        Section {
            if sender.isTransferring {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(sender.status.isEmpty ? "Sending…".localized : sender.status)
                        Spacer()
                        Text("\(Int((sender.progress * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: sender.progress)
                        .tint(Theme.v)
                }
            } else {
                Button {
                    startTransfer(to: tv)
                } label: {
                    HStack {
                        Spacer()
                        Label(transferButtonTitle, systemImage: "paperplane.fill")
                            .font(.headline)
                        Spacer()
                    }
                }
                .disabled(!canStartTransfer)
            }
        }
    }

    private var transferButtonTitle: String {
        switch mode {
        case .fixedGames(let games):
            return games.count == 1
                ? String(format: "Send “%@”".localized, games[0].title)
                : String(format: "Send %lld Games".localized, games.count)
        case .multiSelectGames:
            return String(format: "Send %lld Selected Games".localized, selectedGameIDs.count)
        case .systemFiles:
            return String(format: "Copy %lld System Files".localized, selectedSystemFiles.count)
        }
    }

    private func startTransfer(to tv: DiscoveredAppleTV) {
        completedMessage = nil
        Task {
            do {
                switch mode {
                case .fixedGames, .multiSelectGames:
                    let games = sendableGames
                    try await sender.sendGames(games, library: library, to: tv)
                    completedMessage = games.count == 1
                        ? String(format: "Sent %@ to %@.".localized, games[0].title, tv.name)
                        : String(format: "Sent %lld games to %@.".localized, games.count, tv.name)
                case .systemFiles:
                    let chosen = installedSystemFiles
                        .filter { selectedSystemFiles.contains($0.relativePath) }
                        .map { (relativePath: $0.relativePath, url: $0.url) }
                    let note = try await sender.sendSystemFiles(chosen, title: "System files".localized, replaceExisting: replaceExisting, to: tv)
                    completedMessage = [String(format: "Copied %lld system files to %@.".localized, chosen.count, tv.name), note]
                        .compactMap { $0 }
                        .joined(separator: " ")
                }
            } catch {
                sender.errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Pairing Code Sheet

    private func pairingSheet(for tv: DiscoveredAppleTV) -> some View {
        NavigationStack {
            Form {
                Section {
                    TextField("6-digit code", text: $pairingCodeInput)
                        .keyboardType(.numberPad)
                        .font(.title2.monospacedDigit())
                } header: {
                    Text(String(format: "Pair with %@".localized, tv.name))
                } footer: {
                    Text("Enter the 6-digit pairing code shown on your Apple TV in Receive Games or Settings.")
                }

                if let pairingError {
                    Section {
                        Text(pairingError)
                            .foregroundStyle(.red)
                    }
                }

                if let verificationCode {
                    Section {
                        Text(TVTransfer.formattedPairingCode(verificationCode))
                            .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(Theme.v)
                            .frame(maxWidth: .infinity)
                        Button("Numbers Match") { matchPrompt.answer(true) }
                            .frame(maxWidth: .infinity)
                        Button("Numbers Are Different", role: .destructive) { matchPrompt.answer(false) }
                            .frame(maxWidth: .infinity)
                    } header: {
                        Text("Compare with your Apple TV")
                    } footer: {
                        Text("Pair only if your Apple TV shows the same number, and confirm it there too.")
                    }
                }

                Section {
                    Button {
                        isPairing = true
                        pairingError = nil
                        Task {
                            do {
                                _ = try await sender.pair(with: tv, code: pairingCodeInput) { code in
                                    await withCheckedContinuation { continuation in
                                        matchPrompt.continuation = continuation
                                        verificationCode = code
                                    }
                                }
                                selectedTV = tv
                                pairingTV = nil
                            } catch {
                                pairingError = error.localizedDescription
                            }
                            verificationCode = nil
                            isPairing = false
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if isPairing { ProgressView() }
                            else { Text("Pair").font(.headline) }
                            Spacer()
                        }
                    }
                    .disabled(isPairing || pairingCodeInput.filter(\.isNumber).count != 6)
                }
            }
            .navigationTitle("Pairing Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        matchPrompt.answer(false)
                        pairingTV = nil
                    }
                }
            }
            .onDisappear { matchPrompt.answer(false) }
        }
    }
}

/// Holds the pairing's wait for "do both screens show the same number?" until the person answers.
@MainActor
final class TVMatchPrompt {
    var continuation: CheckedContinuation<Bool, Never>?

    func answer(_ matches: Bool) {
        continuation?.resume(returning: matches)
        continuation = nil
    }
}
