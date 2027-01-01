#if !os(tvOS)
import AuthenticationServices
#endif
import Observation
import UIKit

extension Notification.Name {
    static let texelLibraryContentsChanged = Notification.Name("TexelLibraryContentsChanged")
}

@MainActor @Observable
final class CloudSync {
    /// Library games that came from the player's cloud game folders (`CloudGames`, iPhone and iPad only).
    private static var cloudSourcedGames: Set<UUID> {
        #if os(tvOS)
        []
        #else
        CloudGames.savedGameIDs()
        #endif
    }

    private(set) var connection: SyncConnection?
    private(set) var lastSync: Date?
    /// When a pass last brought in a save from another device, and last sent one of this device's.
    private(set) var lastReceived: Date?
    private(set) var lastSent: Date?
    private(set) var automatic = true
    private(set) var isWorking = false
    private(set) var signingIn = false
    private(set) var status = ""
    private(set) var problem: String?
    private(set) var conflicts: [SyncConflict] = []
    /// What the last finished pass did, shown under "Last sync".
    private(set) var report: SyncReport?
    /// Whether iCloud Drive has sent this device's catalog on to the cloud. Nil for services that upload directly.
    private(set) var uploadState: SyncUploadState?
    /// Google Drive: how far the copy in the visible Texel folder has got (`DriveFolderMirror`).
    private(set) var driveFolder: DriveFolderReport?
    /// Google Drive: what this device copies into the Texel folder.
    private(set) var driveFolderContents = DriveFolderContents.standard
    /// Whether this device's games go to the cloud and other devices' games come here (`SyncGamesSwitch`). Off,
    /// only saves and save states sync. Always on for Apple TV, whose library is the other devices' games.
    private(set) var syncGames = true
    /// The name other devices show beside this device's saves when two versions need a choice. Since iOS 16,
    /// `UIDevice.name` is only "iPhone" or "iPad", so the player can name each device.
    private(set) var deviceName: String?
    /// iCloud Sync is part of Texel Pro. `TexelApp` passes the entitlement in once StoreKit has checked it.
    private(set) var proActive = false
    /// On-demand ROM download state (Apple TV).
    private(set) var downloadingGameID: Game.ID?
    private(set) var downloadProgress: Double = 0
    @ObservationIgnored private var downloadTask: Task<Game, Error>?
    @ObservationIgnored private weak var library: LibraryStore?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private var players = Set<UUID>()
    @ObservationIgnored private var active = false
    @ObservationIgnored private var retry = false
    /// A pass was asked for (a game just closed, say) and hasn't started yet.
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private let signIn = CloudSignIn()
    /// `syncGames` for the pass that is running, which reads it before each game file.
    @ObservationIgnored private let gamesSwitch = SyncGamesSwitch(true)
    #if DEBUG
    /// `-driveFolderDemo`: a Google Drive connection for screenshots, never saved or synced.
    @ObservationIgnored private var demo = false
    #endif

    private struct Settings: Codable {
        var connection: SyncConnection?
        var automatic: Bool
        var lastSync: Date?
        var deviceName: String?
        var lastReceived: Date?
        var lastSent: Date?
        var driveFolder: DriveFolderReport?
        var driveFolderContents: DriveFolderContents?
        /// From 1.0.10. Nil in settings saved by earlier versions (`syncsGames(settings:)`).
        var syncGames: Bool?
    }

    /// Whether a connection syncs games, from its saved settings. Settings saved before 1.0.10 have neither 1.0.10
    /// field: those connections always synced games and keep doing so, so nobody updating from 1.0.9 stops getting
    /// their games on their other devices. Before this setting existed, 1.0.10 test builds offered only Google
    /// Drive's Texel folder choice, and "Saves only" (or "Off") there meant games should stay off the cloud.
    nonisolated static func syncsGames(saved: Bool?, service: SyncService?, folderContents: DriveFolderContents?) -> Bool {
        #if os(tvOS)
        return true
        #else
        if let saved { return saved }
        guard service == .google, let folderContents else { return true }
        return folderContents == .savesAndGames
        #endif
    }

    /// `syncsGames(saved:service:folderContents:)` for a settings file, for tests.
    nonisolated static func syncsGames(settings data: Data) throws -> Bool {
        let saved = try JSONDecoder().decode(Settings.self, from: data)
        return syncsGames(saved: saved.syncGames, service: saved.connection?.service, folderContents: saved.driveFolderContents)
    }

    /// A new connection's games choice. Games take the most room, so they start off and the player turns them on.
    /// iCloud Sync is the exception: it promises games on every device, and Apple TV gets its games through it.
    nonisolated static func syncsGames(newConnection service: SyncService) -> Bool {
        #if os(tvOS)
        return true
        #else
        return service == .iCloud
        #endif
    }

    private static var settingsURL: URL {
        TVStorage.supportDirectory.appendingPathComponent("CloudSync/settings.json")
    }

    init() {
        let data: Data?
        if FileManager.default.fileExists(atPath: Self.settingsURL.path) {
            data = try? Data(contentsOf: Self.settingsURL)
        } else {
            #if os(tvOS)
            data = TVStorage.loadCloudSettingsMirror()
            #else
            data = nil
            #endif
        }
        guard let data else { return }
        do {
            let saved = try JSONDecoder().decode(Settings.self, from: data)
            connection = saved.connection
            automatic = saved.automatic
            lastSync = saved.lastSync
            deviceName = saved.deviceName
            lastReceived = saved.lastReceived
            lastSent = saved.lastSent
            driveFolder = saved.driveFolder
            driveFolderContents = saved.driveFolderContents ?? .standard
            syncGames = Self.syncsGames(saved: saved.syncGames, service: saved.connection?.service, folderContents: saved.driveFolderContents)
            fitFolderToGames()
            gamesSwitch.isOn = syncGames
        } catch { problem = error.localizedDescription }
    }

    private func persist() throws {
        #if DEBUG
        if demo { return }
        #endif
        var directory = Self.settingsURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let settings = Settings(connection: connection, automatic: automatic, lastSync: lastSync, deviceName: deviceName,
                                lastReceived: lastReceived, lastSent: lastSent, driveFolder: driveFolder,
                                driveFolderContents: driveFolderContents, syncGames: syncGames)
        let data = try JSONEncoder().encode(settings)
        try data.write(to: Self.settingsURL, options: .atomic)
        #if os(tvOS)
        TVStorage.saveCloudSettingsMirror(data)
        #endif
    }

    func attach(_ library: LibraryStore) {
        self.library = library
        #if DEBUG
        if connection == nil, let folder = Self.testFolder {
            // Two-simulator checks move games as well as saves.
            try? connect(SyncConnection(service: .folder, folderName: folder.lastPathComponent), syncGames: true)
            return
        }
        // Screenshots of Settings › Cloud Sync with Google Drive: a connection and a finished Texel folder copy,
        // without signing in. Nothing is saved, and Sync now does nothing. Games are off unless `-demoSyncGames`.
        if connection == nil, ProcessInfo.processInfo.arguments.contains("-driveFolderDemo") {
            demo = true
            connection = SyncConnection(service: .google)
            automatic = false
            syncGames = ProcessInfo.processInfo.arguments.contains("-demoSyncGames")
            driveFolderContents = .savesOnly
            lastSync = Date()
            var report = DriveFolderReport()
            report.copied = 214
            report.total = 214
            report.contents = .savesOnly
            report.folderID = "demo"
            driveFolder = report
            return
        }
        #endif
        schedule()
    }

    #if DEBUG
    /// Simulator test hook: `-syncFolder /path/on/the/Mac` connects the folder service straight to that directory,
    /// without the Files picker, so two simulators can share one folder.
    nonisolated static var testFolder: URL? {
        UserDefaults.standard.string(forKey: "syncFolder").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
    #endif

    /// Leaving the screen no longer stops a pass. A player who closes a game and puts the phone down a second
    /// later would otherwise never send that save, and the other device would never get it. iOS gives a
    /// background task about half a minute; when that runs out, the pass stops and the next one picks up.
    func foreground(_ value: Bool) {
        active = value
        if value {
            schedule()
            return
        }
        scheduled?.cancel()
        if pending, work == nil { syncNow() }
        if work != nil { holdInBackground() }
    }

    private func holdInBackground() {
        guard background == .invalid else { return }
        background = UIApplication.shared.beginBackgroundTask(withName: "Cloud Sync") { [weak self] in
            MainActor.assumeIsolated {
                self?.work?.cancel()
                self?.endBackground()
            }
        }
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    func beginPlaying(_ id: UUID) {
        players.insert(id)
        scheduled?.cancel()
        work?.cancel()
    }
    func endPlaying(_ id: UUID) { players.remove(id); schedule() }
    /// Whether a game is open, so nothing else takes over the screen.
    var isPlaying: Bool { !players.isEmpty }
    /// Games open right now; making room on Apple TV never deletes them.
    var playingIDs: Set<UUID> { players }
    func libraryChanged() { work?.cancel(); schedule() }

    /// The generic model name ("iPhone", "iPad"), used until the player names this device.
    static var defaultDeviceName: String { UIDevice.current.name }
    var effectiveDeviceName: String { deviceName ?? Self.defaultDeviceName }

    func setDeviceName(_ value: String) {
        let trimmed = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        deviceName = trimmed.isEmpty ? nil : trimmed
        do { try persist() } catch { problem = error.localizedDescription }
    }

    /// Without Pro, an iCloud Sync connection stays in place but does not run, so a renewed subscription picks
    /// up where it left off.
    func setPro(_ value: Bool) {
        guard proActive != value else { return }
        proActive = value
        if value { schedule() } else if connection?.service == .iCloud { stop() }
    }

    private var allowed: Bool { connection?.service != .iCloud || proActive }

    /// Whether saves on this device have a working cloud copy. On Apple TV, where saves sit in a cache tvOS may
    /// clear, the library warns whenever this is false.
    var protectsSaves: Bool { connection != nil && allowed }

    /// Turns on iCloud Sync. Only one service syncs at a time.
    func enableICloud() {
        guard proActive else { return }
        do {
            automatic = true
            try connect(SyncConnection(service: .iCloud))
        } catch { problem = error.localizedDescription }
    }

    func setAutomatic(_ value: Bool) {
        automatic = value
        do { try persist() } catch { problem = error.localizedDescription }
        if value { schedule() } else { scheduled?.cancel() }
    }

    private func schedule(after delay: Duration = .seconds(1)) {
        scheduled?.cancel()
        guard automatic, connection != nil, allowed, players.isEmpty else { return }
        pending = true
        guard active else { return }
        scheduled = Task {
            do { try await Task.sleep(for: delay) } catch { return }
            if work != nil { retry = true } else { syncNow() }
        }
    }

    /// Another device's saves don't announce themselves. While Texel is open and idle, look again now and then,
    /// and sooner while files another device listed are still on their way.
    private func scheduleCheck() {
        guard active, !retry else { return }
        let moving = driveFolder?.unfinished == true
        schedule(after: (report?.waiting ?? 0) > 0 || uploadState == .pending || moving ? .seconds(60) : .seconds(300))
        pending = false
    }

    func chooseFolder(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() else { problem = "Files did not grant access to that folder."; return }
        defer { url.stopAccessingSecurityScopedResource() }
        do {
            let path = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
            guard !path.starts(with: TVStorage.documentsDirectory.resolvingSymlinksInPath().pathComponents) else {
                throw SyncProblem("Choose a cloud folder outside Texel’s local game library.")
            }
            let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            try connect(SyncConnection(service: .folder, bookmark: bookmark, folderName: url.lastPathComponent))
        } catch { problem = error.localizedDescription }
    }

    func connectAccount(_ service: SyncService) async {
        guard !signingIn, !isWorking else { return }
        signingIn = true
        defer { signingIn = false }
        do {
            let new = try await signIn.connect(service)
            do { try connect(new) } catch { SyncCredentials.forget(new.id); throw error }
        } catch {
            #if !os(tvOS)
            if let authError = error as? ASWebAuthenticationSessionError, authError.code == .canceledLogin { return }
            #endif
            problem = error.localizedDescription
        }
    }

    #if !os(tvOS)
    /// Google accounts connected before 1.0.10 can see only Drive's hidden app data. Signing in again adds the
    /// permission for the Texel folder; the connection, and this device's place in the cloud catalogs, stay the same.
    func allowDriveFolder() async {
        guard let connection, connection.service == .google, !signingIn, !isWorking else { return }
        signingIn = true
        defer { signingIn = false }
        do {
            try await signIn.reauthorize(connection)
            driveFolder?.needsAccess = false
            syncNow()
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
        } catch { problem = error.localizedDescription }
    }
    #endif

    /// The Texel folder can copy games only when they sync: with games off there are none of this device's to copy.
    private func fitFolderToGames() {
        if !syncGames, driveFolderContents == .savesAndGames { driveFolderContents = .savesOnly }
    }

    /// Turns syncing games on or off for this device. Never deletes anything: games already in the cloud stay there,
    /// and saves keep syncing either way. A pass that is running stops sending games at its next file; the pass
    /// after it uploads and downloads games again, or takes this device's un-uploaded games out of its catalog.
    func setSyncGames(_ value: Bool) {
        #if os(tvOS)
        guard value else { return }
        #endif
        guard value != syncGames else { return }
        let old = (syncGames, driveFolderContents)
        syncGames = value
        fitFolderToGames()
        do { try persist() } catch {
            (syncGames, driveFolderContents) = old
            problem = error.localizedDescription
            return
        }
        gamesSwitch.isOn = value
        if connection != nil { if work != nil { retry = true } else { syncNow() } }
    }

    /// Saves and games, saves only, or off. Never deletes anything: game copies already in the folder stay there, and
    /// syncing in Drive's hidden app data goes on whatever the choice.
    func setDriveFolderContents(_ value: DriveFolderContents) {
        guard value != driveFolderContents, syncGames || value != .savesAndGames else { return }
        let old = driveFolderContents
        driveFolderContents = value
        do { try persist() } catch { driveFolderContents = old; problem = error.localizedDescription; return }
        // Bring the folder (and the progress line) up to date with the new choice.
        if value != .off, connection?.service == .google { if work != nil { retry = true } else { syncNow() } }
    }

    private func connect(_ new: SyncConnection, syncGames games: Bool? = nil) throws {
        guard connection == nil, work == nil else { throw SyncProblem("Disconnect the current service before choosing another.") }
        connection = new
        lastSync = nil
        lastReceived = nil
        lastSent = nil
        driveFolder = nil
        syncGames = games ?? Self.syncsGames(newConnection: new.service)
        fitFolderToGames()
        gamesSwitch.isOn = syncGames
        do { try persist() } catch { connection = nil; throw error }
        problem = nil
        syncNow()
    }

    func disconnect() {
        guard let old = connection, work == nil else { return }
        scheduled?.cancel()
        let date = lastSync
        connection = nil
        lastSync = nil
        lastReceived = nil
        lastSent = nil
        driveFolder = nil
        do { try persist() } catch { connection = old; lastSync = date; problem = error.localizedDescription; return }
        SyncCredentials.forget(old.id)
        try? FileManager.default.removeItem(at: Self.driveFolderState(old.id))
        try? FileManager.default.removeItem(at: Self.settingsURL.deletingLastPathComponent().appendingPathComponent(old.id.uuidString + ".json"))
        try? FileManager.default.removeItem(at: Self.settingsURL.deletingLastPathComponent().appendingPathComponent("Transfers-" + old.id.uuidString))
        try? FileManager.default.removeItem(at: Self.settingsURL.deletingLastPathComponent().appendingPathComponent("Transfers-" + old.id.uuidString + ".ondemand"))
        conflicts = []
        report = nil
        uploadState = nil
        problem = nil
        status = ""
    }

    func stop() { scheduled?.cancel(); retry = false; work?.cancel() }

    func syncNow(restoreRemoved: Bool = false, choice: SyncChoice? = nil) {
        #if DEBUG
        if demo { return }
        #endif
        guard let connection, let library, work == nil, players.isEmpty else { return }
        guard allowed else { problem = "iCloud Sync is part of Texel Pro."; return }
        scheduled?.cancel()
        pending = false
        isWorking = true
        problem = nil
        status = "Checking cloud library"
        let games = library.games, root = library.gamesDirectory, device = effectiveDeviceName
        let contents = driveFolderContents, gamesSwitch = gamesSwitch
        work = Task {
            defer {
                isWorking = false
                work = nil
                status = ""
                if retry { retry = false; schedule() } else if !Task.isCancelled { scheduleCheck() }
                endBackground()
            }
            do {
                let result = try await Self.synchronize(connection, store: library, games: games, root: root, device: device,
                                                        restore: restoreRemoved, choice: choice, folderContents: contents,
                                                        gameSync: gamesSwitch) { self.status = $0 }
                conflicts = result.conflicts
                report = result.report
                uploadState = result.upload
                if let folder = result.folder { driveFolder = folder }
                if case .failed(let reason) = result.upload {
                    problem = String(format: "iCloud Drive can’t upload this device’s saves: %@".localized, reason)
                }
                lastSync = Date()
                if result.report.received > 0 { lastReceived = lastSync }
                if result.report.sent > 0 { lastSent = lastSync }
                try persist()
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
        if !active { holdInBackground() }
    }

    /// Downloads one cloud-indexed (or cache-evicted) game on demand, reporting progress and supporting cancellation.
    func downloadGame(_ game: Game, in library: LibraryStore) async throws -> Game {
        if library.isCachedLocally(game) { return game }
        guard let connection else { throw SyncProblem("Connect Cloud Sync or iCloud Sync in Settings to download this game.") }
        guard allowed else { throw SyncProblem("iCloud Sync is part of Texel Pro.") }
        guard let key = game.syncKey else {
            throw SyncProblem("This game isn’t linked to Cloud Sync. Send it again from your iPhone or iPad.")
        }
        // Only games this connection can bring back may be deleted to make room (Apple TV only).
        if TVSupport.isTV {
            try library.ensureRoomInCache(for: game.sizeBytes, keeping: players.union([game.id]), canRedownload: protectsSaves)
        }
        downloadTask?.cancel()
        downloadingGameID = game.id
        downloadProgress = 0
        let root = library.gamesDirectory
        let device = effectiveDeviceName
        let task = Task<Game, Error> {
            let (entry, staging) = try await Self.fetchSingleGame(connection, key: key, root: root, device: device) { progress in
                self.downloadProgress = progress
            }
            let size = entry.files.values.reduce(Int64(0)) { $0 + $1.size }
            return try library.installDownloadedGame(game.id, from: staging, fileName: entry.launch, sizeBytes: size)
        }
        downloadTask = task
        defer {
            if downloadingGameID == game.id {
                downloadingGameID = nil
                downloadProgress = 0
                downloadTask = nil
            }
        }
        return try await task.value
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        downloadingGameID = nil
        downloadProgress = 0
    }

    private nonisolated static func makeStorage(for connection: SyncConnection) throws -> SyncStorage {
        switch connection.service {
        case .folder:
            #if DEBUG
            if connection.bookmark == nil, let folder = testFolder {
                return FolderSyncStorage(directory: folder)
            }
            #endif
            guard let bookmark = connection.bookmark else { throw SyncProblem("Reconnect your sync folder in Settings.") }
            return try FolderSyncStorage(bookmark: bookmark)
        case .iCloud: return UbiquitySyncStorage()
        case .google, .dropbox: return AccountSyncStorage(connection)
        }
    }

    private nonisolated static func fetchSingleGame(
        _ connection: SyncConnection,
        key: String,
        root: URL,
        device: String,
        progress: @escaping @MainActor (Double) -> Void
    ) async throws -> (entry: SyncedGame, staging: URL) {
        let storage = try makeStorage(for: connection)
        let disk = try SyncDisk(support: TVStorage.supportDirectory, games: root, writer: connection.id)
        let engine = SyncEngine(storage: storage, disk: disk, writer: connection.id, deviceName: device, onDemandGames: true)
        return try await engine.downloadGame(key: key, progress: progress)
    }

    private nonisolated static func synchronize(_ connection: SyncConnection, store: LibraryStore, games: [Game], root: URL, device: String,
                                                restore: Bool, choice: SyncChoice?, folderContents: DriveFolderContents,
                                                gameSync: SyncGamesSwitch, status: @MainActor (String) -> Void) async throws
        -> (conflicts: [SyncConflict], report: SyncReport, upload: SyncUploadState?, folder: DriveFolderReport?) {
        try SaveStateStore.finishWritesForSync()
        #if !os(tvOS)
        WiiUSession.finishWritesForSync()
        #endif
        try Task.checkCancellation()
        let storage = try makeStorage(for: connection)
        let disk = try SyncDisk(support: TVStorage.supportDirectory, games: root, writer: connection.id)
        // Saves deleted with their game stay in the cloud (`SyncForgottenSaves`).
        try SyncForgottenSaves.apply(to: disk)
        // Whatever this pass manages to bring in, the timeline can say which device made it. A pass that stops
        // halfway has still saved its journal for the saves it installed.
        defer { try? SaveOrigins(journal: disk.journal, writer: connection.id).save() }
        let engine = SyncEngine(storage: storage, disk: disk, writer: connection.id, deviceName: device, onDemandGames: TVSupport.isTV,
                                games: gameSync)
        let conflicts = try await engine.run(store: store, games: games, restoreRemoved: restore, choice: choice,
                                             cloudSourced: Self.cloudSourcedGames, status: status)
        // Google Drive: bring the visible Texel folder up to date from app data, unless the player turned it off. Its
        // problems stay in its own report.
        var folder: DriveFolderReport?
        if connection.service == .google, folderContents != .off {
            let mirror = DriveFolderMirror(appData: storage, drive: GoogleDriveFolderAPI(connection), stateFile: driveFolderState(connection.id),
                                           writer: connection.id, deviceName: device, contents: folderContents)
            folder = await mirror.runReporting(local: engine.localFiles, status: status)
        }
        return (conflicts, engine.report, await storage.uploadState(of: engine.catalogName), folder)
    }

    /// The Texel folder copy's open uploads and what it has checked, beside the sync journal.
    nonisolated static func driveFolderState(_ id: UUID) -> URL {
        TVStorage.supportDirectory.appendingPathComponent("CloudSync/DriveFolder-" + id.uuidString + ".json")
    }
}
