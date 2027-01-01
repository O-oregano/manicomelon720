import SwiftUI

// MARK: - Library row

/// The Library's "In the cloud" row: games in the player's cloud folders that aren't on this device. A tap opens the
/// game's card, which downloads it.
struct CloudGamesRow: View {
    var system: GameSystem?
    var query: String
    var compact: Bool
    @State private var selected: CloudGame?
    private var cloud: CloudGames { .shared }

    @Environment(AppModel.self) private var app

    var body: some View {
        let games = cloud.notDownloaded(in: system, matching: query)
        // The card is presented outside the `if`: downloading the last cloud game empties the row while it is open.
        // A VStack, not a Group: a Group hands its modifiers to its children, so the sheet would still go with the row.
        VStack(spacing: 0) { if !games.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Label("In the cloud", systemImage: "icloud")
                        .font(Theme.display(compact ? 20 : 22))
                        .labelStyle(.titleOnly)
                    Text("Tap a game to download it")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .padding(.horizontal, 20)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(games) { game in
                            Button { selected = game } label: { CloudGameTile(game: game, width: compact ? 104 : 128) }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("cloudGame.\(game.primary.name)")
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 4)
                }
                .scrollIndicators(.hidden)
            }
        } }
        .sheet(item: $selected, onDismiss: { if let game = cloud.takePlayAfterCard() { app.play(game) } }) { game in
            Group { CloudGameSheet(gameID: game.id) }.texelEnvironment()
        }
    }
}

/// A cloud game's cover with a cloud badge, its name and size, and the download's progress while it runs.
struct CloudGameTile: View {
    let game: CloudGame
    var width: CGFloat
    private var cloud: CloudGames { .shared }

    var body: some View {
        let aspect = game.system?.boxAspect ?? 0.71
        VStack(alignment: .leading, spacing: 6) {
            GameArtwork(game: game.artworkGame, showsTitle: true, art: .box, showsSystemTag: game.system != nil, showsFavorite: false)
                .aspectRatio(aspect, contentMode: .fit)
                .frame(width: width)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5) }
                .overlay(alignment: .topTrailing) { badge.padding(6) }
                .overlay {
                    if let progress = cloud.downloads[game.id] {
                        ZStack {
                            Color.black.opacity(0.5)
                            ProgressView(value: progress).progressViewStyle(.circular).tint(.white).controlSize(.large)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            Text(game.title)
                .font(.system(.caption, design: .rounded, weight: .semibold))
                .lineLimit(2, reservesSpace: true)
            Text([game.system?.tag, game.sizeText].compactMap { $0 }.joined(separator: " · "))
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: width)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: "%@, in the cloud, %@".localized, game.title, game.sizeText))
    }

    private var badge: some View {
        Image(systemName: cloud.downloadProblems[game.id] == nil ? "icloud.and.arrow.down" : "exclamationmark.icloud")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(.black.opacity(0.55), in: Circle())
            .accessibilityHidden(true)
    }
}

// MARK: - A game's card

/// What a cloud game is and what it takes to play it: its size, the room on this device, and the download.
struct CloudGameSheet: View {
    let gameID: CloudGame.ID
    @Environment(ControllerManager.self) private var pad
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?
    /// A download finishing after the card was closed adds the game without starting it.
    @State private var shown = false
    private var cloud: CloudGames { .shared }
    private var game: CloudGame? { cloud.games.first { $0.id == gameID } }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let game { content(game) }
            }
            .background(AuroraBackground(intensity: 0.6))
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .onAppear {
            shown = true
            // With a controller: A downloads and plays (or cancels a running download), B closes.
            pad.push("cloudGame") { command in
                guard let game else { return }
                switch command {
                case .confirm:
                    if cloud.downloads[game.id] != nil { cloud.cancelDownload(game.id) }
                    else if cloud.hasRoom(for: game) != false { start(game, play: true) }
                case .back: dismiss()
                default: break
                }
            }
        }
        .onDisappear { shown = false; pad.pop("cloudGame") }
    }

    @ViewBuilder
    private func content(_ game: CloudGame) -> some View {
        let downloading = cloud.downloads[game.id]
        let room = cloud.hasRoom(for: game)
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 16) {
                GameArtwork(game: game.artworkGame, showsTitle: true, art: .box, showsSystemTag: game.system != nil, showsFavorite: false)
                    .aspectRatio(game.system?.boxAspect ?? 0.71, contentMode: .fit)
                    .frame(width: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    Text(game.title).font(Theme.display(22)).fixedSize(horizontal: false, vertical: true)
                    Text(game.system?.name ?? "Console found after download".localized).foregroundStyle(.secondary)
                    Label(cloud.source(game.sourceID).map { $0.name == $0.serviceTitle ? $0.name : "\($0.serviceTitle) · \($0.name)" } ?? "",
                          systemImage: "icloud")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text(game.primary.path).font(.caption2).foregroundStyle(.tertiary).lineLimit(2)
                }
            }
            sizeCard(game, room: room)
            if let downloading {
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(value: downloading) {
                        Text(downloading >= 1 ? "Adding to your library…" : "Downloading…")
                    } currentValueLabel: {
                        Text(String(format: "%@ of %@".localized,
                                    ByteCountFormatter.string(fromByteCount: Int64(Double(game.size) * downloading), countStyle: .file),
                                    game.sizeText))
                    }
                    Button("Cancel download", role: .cancel) { cloud.cancelDownload(game.id) }
                        .accessibilityIdentifier("cloudGame.cancel")
                }
                .padding(14)
                .contentCard(cornerRadius: 16)
            } else {
                VStack(spacing: 10) {
                    Button { start(game, play: true) } label: {
                        Label("Download and play", systemImage: "play.fill")
                            .font(Theme.display(17))
                            .foregroundStyle(Theme.onAccent)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(Theme.brand, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("cloudGame.downloadAndPlay")
                    Button { start(game, play: false) } label: {
                        Label(String(format: "Keep on this %@".localized, UIDevice.current.model), systemImage: "arrow.down.circle")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .accessibilityIdentifier("cloudGame.keep")
                }
                .disabled(room == false)
                .opacity(room == false ? 0.5 : 1)
            }
            if let message = problem ?? cloud.downloadProblems[game.id] {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("cloudGame.problem")
            }
            Text("Saves stay on this device and in Cloud Sync. After you play, the game’s page has Remove download to free the space and keep the game here, ready to download again.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(20)
    }

    private func sizeCard(_ game: CloudGame, room: Bool?) -> some View {
        let free = cloud.freeSpace()
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Download size")
                Spacer()
                Text(game.sizeText).monospacedDigit().bold()
            }
            if let free {
                HStack {
                    Text(String(format: "Free on this %@".localized, UIDevice.current.model))
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)).monospacedDigit()
                }
                .foregroundStyle(.secondary)
            }
            if room == false, let free {
                Text(CloudGames.notEnoughSpace(game, free: free, needed: cloud.spaceNeeded(for: game)))
                    .font(.footnote).foregroundStyle(.orange)
                    .accessibilityIdentifier("cloudGame.noRoom")
            } else if game.isLarge {
                Text("This is a large game. Use Wi-Fi, and keep Texel open until the download finishes.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("cloudGame.large")
            }
        }
        .padding(14)
        .contentCard(cornerRadius: 16)
    }

    private func start(_ game: CloudGame, play: Bool) {
        problem = nil
        Task {
            do {
                let added = try await cloud.download(game)
                guard shown else { return }
                // The card's presenter starts the game in its onDismiss, once the card has fully closed.
                if play { cloud.playAfterCard = added }
                dismiss()
            } catch is CancellationError {
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

// MARK: - Settings

/// Settings › Games in the cloud: the folders Texel lists games from.
struct CloudGamesSettingsView: View {
    @State private var pickFolder = false
    @State private var working = false
    @State private var problem: String?
    @State private var dropboxSource: CloudGameSource?
    @State private var signIn = CloudGameSignIn()
    private var cloud: CloudGames { .shared }

    var body: some View {
        List {
            Section {
                Text("Keep your games in Google Drive, Dropbox or iCloud Drive and play them without copying the whole library. Texel lists them in the Library with a cloud badge and downloads a game only when you play it.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !cloud.sources.isEmpty {
                Section("Your game folders") {
                    ForEach(cloud.sources) { source in sourceRow(source) }
                }
            }
            Section {
                Button { add(.google) } label: { Label("Add from Google Drive", systemImage: "externaldrive.badge.icloud") }
                    .disabled(!SyncService.google.configured)
                    .accessibilityIdentifier("cloudGames.addGoogle")
                Button { add(.dropbox) } label: { Label("Add a Dropbox folder", systemImage: "shippingbox") }
                    .disabled(!SyncService.dropbox.configured)
                Button { pickFolder = true } label: { Label("Add an iCloud Drive or Files folder", systemImage: "folder") }
                if working { ProgressView("Signing in") }
            } header: {
                Text("Add a game folder")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Google Drive: Google’s picker opens. Pick your games folder and the games in it (select all), and Texel can read only what you pick. Google Drive folders can’t be chosen through Files: the Google Drive app doesn’t let other apps open its folders.")
                    Text("If the picker opens on Recent and looks empty, switch it to My Drive.")
                }
            }
            if let problem {
                Section { Text(problem).foregroundStyle(.secondary) }
            }
        }
        .disabled(working)
        .navigationTitle("Games in the cloud")
        .texelFileImporter(isPresented: $pickFolder, allowedContentTypes: [.folder]) { result in
            do { addFolder(try result.get()) }
            catch let error as CocoaError where error.code == .userCancelled {}
            catch { problem = error.localizedDescription }
        }
        .sheet(item: $dropboxSource) { source in
            NavigationStack {
                DropboxFolderPicker(source: source, path: "") { chosen in
                    cloud.addSource(chosen)
                    dropboxSource = nil
                } cancel: {
                    SyncCredentials.forget(source.id)
                    dropboxSource = nil
                }
            }
        }
    }

    private func sourceRow(_ source: CloudGameSource) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(source.name, systemImage: source.kind == .folder ? "folder" : "icloud")
                Spacer()
                if cloud.refreshing.contains(source.id) { ProgressView() }
                else {
                    Text(cloud.count(in: source.id), format: .number).foregroundStyle(.secondary)
                        .accessibilityLabel(String(format: "Games: %lld".localized, cloud.count(in: source.id)))
                }
            }
            Text(source.serviceTitle).font(.caption).foregroundStyle(.secondary)
            if let problem = cloud.sourceProblems[source.id] {
                Text(problem).font(.caption).foregroundStyle(.orange)
            }
        }
        .swipeActions {
            Button("Remove", role: .destructive) { cloud.removeSource(source.id) }
        }
        .contextMenu {
            Button { cloud.refresh(source.id) } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            if source.kind == .google {
                Button { add(.google, to: source) } label: { Label("Pick more games", systemImage: "plus") }
            }
            Button(role: .destructive) { cloud.removeSource(source.id) } label: { Label("Remove folder", systemImage: "trash") }
        }
    }

    private func add(_ kind: CloudGameSource.Kind, to existing: CloudGameSource? = nil) {
        problem = nil
        working = true
        Task {
            defer { working = false }
            do {
                switch kind {
                case .google:
                    let pick = try await signIn.pickGoogleDrive(adding: existing)
                    if pick.picked.isEmpty, existing == nil {
                        SyncCredentials.forget(pick.source.id)
                        problem = "Nothing was picked. Add from Google Drive again and pick your games folder and its games.".localized
                        return
                    }
                    cloud.addSource(pick.source)
                case .dropbox:
                    dropboxSource = try await signIn.connectDropbox()
                case .folder:
                    break
                }
            } catch is CancellationError {
            } catch let error as NSError where error.domain == "com.apple.AuthenticationServices.WebAuthenticationSession" && error.code == 1 {
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func addFolder(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() else { problem = "Files did not grant access to that folder.".localized; return }
        defer { url.stopAccessingSecurityScopedResource() }
        do {
            let path = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
            guard !path.starts(with: URL.documentsDirectory.resolvingSymlinksInPath().pathComponents) else {
                throw SyncProblem("Choose a cloud folder outside Texel’s local game library.")
            }
            let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            cloud.addSource(CloudGameSource(kind: .folder, name: url.lastPathComponent, bookmark: bookmark))
        } catch { problem = error.localizedDescription }
    }
}

/// Browses a Dropbox account's folders to choose the one that holds the games.
struct DropboxFolderPicker: View {
    let source: CloudGameSource
    let path: String
    let choose: (CloudGameSource) -> Void
    let cancel: () -> Void
    @State private var folders: [DropboxGameStorage.Entry]?
    @State private var problem: String?

    var body: some View {
        List {
            Section {
                Button {
                    var chosen = source
                    chosen.dropboxPath = path
                    chosen.name = path.isEmpty ? "Dropbox" : (path as NSString).lastPathComponent
                    choose(chosen)
                } label: { Label("Use this folder", systemImage: "checkmark.circle") }
            }
            Section {
                if let folders {
                    if folders.isEmpty { Text("No folders here").foregroundStyle(.secondary) }
                    ForEach(folders, id: \.name) { folder in
                        NavigationLink(folder.name) {
                            DropboxFolderPicker(source: source, path: folder.path_display ?? (path + "/" + folder.name), choose: choose, cancel: cancel)
                        }
                    }
                } else if let problem {
                    Text(problem).foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            } footer: {
                if path.isEmpty {
                    Text("If Dropbox shows only Texel’s own folder, put your games in Dropbox › Apps › Texel and choose them there.")
                }
            }
        }
        .navigationTitle(path.isEmpty ? "Dropbox" : (path as NSString).lastPathComponent)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) } }
        .task {
            do {
                folders = try await DropboxGameStorage(source).entries(path, recursive: false)
                    .filter { $0.tag == "folder" }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            } catch { problem = error.localizedDescription }
        }
    }
}
