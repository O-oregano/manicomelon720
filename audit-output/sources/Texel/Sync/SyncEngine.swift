import Foundation

/// What one pass did, for the Cloud Sync screen.
struct SyncReport: Equatable {
    /// Saves (and games) this pass brought in from other devices.
    var received = 0
    /// Saves this pass published for other devices.
    var sent = 0
    /// Files other devices listed that haven't reached this device yet. They come in on a later pass.
    var waiting = 0
    /// Other installations whose catalogs are in the cloud folder. Zero means this device is alone there.
    var otherDevices = 0
    /// Games the player removed from this device whose saves are still in the cloud.
    var removedGames = 0
}

/// Cloud Sync › Sync games, for one device. Off, the device's games (ROM files) stay on it: none go up, none come
/// down from other devices, and only saves and save states sync. A pass reads it again before each game file, so
/// turning it off mid-pass stops at the next file.
final class SyncGamesSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var on: Bool
    init(_ on: Bool) { self.on = on }
    var isOn: Bool {
        get { lock.withLock { on } }
        set { lock.withLock { on = newValue } }
    }
}

/// One pass, owned by a single task. Other devices always write different catalogs, so offline
/// edits can arrive in either order without replacing another player's account of what changed.
final class SyncEngine {
    private let storage: SyncStorage
    private let disk: SyncDisk
    private let writer: UUID
    private let deviceName: String
    /// When true (Apple TV), remote games are indexed in `LibraryStore` without downloading their ROMs upfront.
    /// Individual games are fetched on demand with `downloadGame(key:progress:)`.
    private let onDemandGames: Bool
    private let gameSync: SyncGamesSwitch
    private var syncsGames: Bool { gameSync.isOn }
    private let fm = FileManager.default
    private let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("texel-sync-" + UUID().uuidString)
    private var objects: [String: CloudObject] = [:]
    private var catalogs: [UUID: SyncCatalog] = [:]
    private var extdataCatalogs: [UUID: SyncCatalog] = [:]
    private var switchCatalogs: [UUID: SyncCatalog] = [:]
    private var sidecars: [UUID: SyncCatalog] = [:]
    private var ownInlineMiis: SaveRevision?
    private var own: SyncCatalog
    private(set) var report = SyncReport()
    /// Where this pass found each local file, by SHA-256. The Google Drive folder copy (`DriveFolderMirror`) reads
    /// from here before it downloads anything from the cloud.
    private(set) var localFiles: [String: URL] = [:]
    /// This installation's catalog, whose upload state tells whether other devices can see its saves yet.
    var catalogName: String { own.name }

    init(storage: SyncStorage, disk: SyncDisk, writer: UUID, deviceName: String, onDemandGames: Bool = false,
         games: SyncGamesSwitch = SyncGamesSwitch(true)) {
        self.storage = storage
        self.disk = disk
        self.writer = writer
        self.deviceName = deviceName
        self.onDemandGames = onDemandGames
        gameSync = games
        own = SyncCatalog(writer: writer)
    }

    /// Every game a device can download, by key. The first device to list a game names it. Games a device listed
    /// only for their saves (`SyncCatalog.localGames`) aren't in the cloud, so they're left out.
    private var cloudLibrary: [String: SyncedGame] {
        catalogs.values.sorted { $0.writer.uuidString < $1.writer.uuidString }
            .reduce(into: [String: SyncedGame]()) { $0.merge($1.cloudGames) { first, _ in first } }
    }

    /// Sync games off: this device's catalog lists a game only when its files are in the cloud already, or when a
    /// save of it needs the entry, marked as kept on this device. Nothing in the cloud is removed.
    private func listOnlyGamesInTheCloud() {
        var kept: [String] = []
        for (key, entry) in own.games where entry.files.values.contains(where: { missing($0, owner: nil) }) {
            if own.saves[key] != nil { kept.append(key) } else { own.games[key] = nil }
        }
        own.localGames = kept.isEmpty ? nil : kept.sorted()
    }

    private func temp() -> URL { scratch.appendingPathComponent(UUID().uuidString) }
    private enum SaveSpace: String {
        case ordinary = "save-", miis = "wii-miis-save-", extdata = "3ds-extdata-save-", switchSave = "switch-save-"
        init(slot: String) {
            if slot == SyncSlot.wiiMiis { self = .miis }
            else if SyncSlot.is3DSExtdata(slot) { self = .extdata }
            else if SyncSlot.isSwitch(slot) { self = .switchSave }
            else { self = .ordinary }
        }
    }
    private func blobName(_ blob: SyncBlob, owner: UUID?, space: SaveSpace = .ordinary) -> String {
        let prefix = space.rawValue
        return owner.map { prefix + "\($0.uuidString)-\(blob.hash)" } ?? "rom-\(blob.hash)"
    }

    private func missing(_ blob: SyncBlob, owner: UUID?, space: SaveSpace = .ordinary) -> Bool {
        let parts = SyncParts(name: blobName(blob, owner: owner, space: space), blob: blob)
        return (0..<parts.count).contains { objects[parts.name($0)] == nil }
    }

    private var partials: URL { disk.stateFile.deletingLastPathComponent().appendingPathComponent("Transfers-" + writer.uuidString) }
    /// Apple TV's play-time downloads keep their partial files apart: a sync pass clears `partials` when it ends,
    /// which would pull a half-downloaded disc out from under a download running at the same time.
    private var onDemandPartials: URL { partials.appendingPathExtension("ondemand") }

    private func readCatalogs() async throws {
        for object in try await storage.list() {
            try Task.checkCancellation()
            // Names from a provider are untrusted. Only generated names become paths or catalog IDs.
            if object.name.hasSuffix(".json") {
                let prefix = ["device-", "wii-miis-", "3ds-extdata-", "switch-saves-"].first { object.name.hasPrefix($0) }
                guard let prefix else { continue }
                if object.name.hasPrefix(prefix),
                   let id = UUID(uuidString: String(object.name.dropFirst(prefix.count).dropLast(5))),
                   object.name == prefix + id.uuidString + ".json" {
                    let file = temp()
                    do { try await storage.download(object, to: file) } catch is SyncNotArrived {
                        // A device this one has never synced with can wait for the next pass. A known device's
                        // catalog can't: without it, this device's older copy of a save could win over the newer one.
                        let known = [disk.journal.generations, disk.journal.miiGenerations, disk.journal.extdataGenerations,
                                     disk.journal.switchGenerations].contains { $0?[id] != nil }
                        if known || id == writer { throw SyncNotArrived() }
                        report.waiting += 1
                        continue
                    }
                    let catalog = try JSONDecoder().decode(SyncCatalog.self, from: Data(contentsOf: file))
                    try catalog.validate(named: object.name)
                    // A retried Drive creation can leave duplicate names. Keep the matching object
                    // handle for the latest generation when replacing either type of catalog.
                    switch prefix {
                    case "3ds-extdata-":
                        guard try catalog.isNewer(than: extdataCatalogs[id]) else { continue }
                        extdataCatalogs[id] = catalog
                    case "switch-saves-":
                        guard try catalog.isNewer(than: switchCatalogs[id]) else { continue }
                        switchCatalogs[id] = catalog
                    case "wii-miis-":
                        guard try catalog.isNewer(than: sidecars[id]) else { continue }
                        sidecars[id] = catalog
                    default:
                        guard try catalog.isNewer(than: catalogs[id]) else { continue }
                        catalogs[id] = catalog
                    }
                }
            }
            objects[object.name] = object
        }
        for (id, generation) in disk.journal.generations where (catalogs[id]?.generation ?? 0) < generation {
            throw SyncProblem("The cloud provider is still catching up with a previous sync. Try again shortly.")
        }
        for (id, catalog) in catalogs { disk.journal.generations[id] = catalog.generation }
        for (id, generation) in disk.journal.miiGenerations ?? [:] where (sidecars[id]?.generation ?? 0) < generation {
            throw SyncProblem("The cloud provider is still catching up with Wii Mii changes. Try again shortly.")
        }
        ownInlineMiis = catalogs[writer]?.miis
        for (id, sidecar) in sidecars {
            // Early versions stored the revision in the main catalog. A newer revision from
            // either representation wins, including a deletion with an empty file map.
            let inline = catalogs[id]?.miis.map { SyncCatalog(miis: $0) }
            if try sidecar.isNewer(than: inline) {
                catalogs[id, default: SyncCatalog(writer: id)].saves[SyncSlot.consoleKey, default: [:]][SyncSlot.wiiMiis] = sidecar.miis
            }
        }
        if !sidecars.isEmpty { disk.journal.miiGenerations = sidecars.mapValues(\.generation) }
        for (id, generation) in disk.journal.extdataGenerations ?? [:] where (extdataCatalogs[id]?.generation ?? 0) < generation {
            throw SyncProblem("The cloud provider is still catching up with Nintendo 3DS extra data. Try again shortly.")
        }
        for (id, catalog) in extdataCatalogs {
            catalogs[id, default: SyncCatalog(writer: id)].saves[SyncSlot.consoleKey, default: [:]].merge(catalog.extdata) { _, latest in latest }
        }
        if !extdataCatalogs.isEmpty { disk.journal.extdataGenerations = extdataCatalogs.mapValues(\.generation) }
        for (id, generation) in disk.journal.switchGenerations ?? [:] where (switchCatalogs[id]?.generation ?? 0) < generation {
            throw SyncProblem("The cloud provider is still catching up with Switch saves. Try again shortly.")
        }
        for (id, catalog) in switchCatalogs {
            catalogs[id, default: SyncCatalog(writer: id)].saves[SyncSlot.consoleKey, default: [:]].merge(catalog.switchSaves) { _, latest in latest }
        }
        if !switchCatalogs.isEmpty { disk.journal.switchGenerations = switchCatalogs.mapValues(\.generation) }
        if let previous = catalogs[writer] { own = previous }
    }

    private func publish(_ catalog: SyncCatalog, named name: String) async throws {
        let file = temp()
        try JSONEncoder().encode(catalog).write(to: file, options: .atomic)
        objects[name] = try await storage.upload(file, name: name, replacing: objects[name])
    }

    private func upload(_ files: [String: SyncBlob], urls: [String: URL], owner: UUID?, space: SaveSpace = .ordinary) async throws {
        for (key, blob) in files {
            try Task.checkCancellation()
            // Sync games turned off during the pass: no further game file goes up.
            if owner == nil, !syncsGames { return }
            guard missing(blob, owner: owner, space: space) else { continue }
            let parts = SyncParts(name: blobName(blob, owner: owner, space: space), blob: blob)
            guard let url = urls[key] else { throw SyncProblem("A local sync file is missing.") }
            let snapshot = temp()
            defer { try? fm.removeItem(at: snapshot) }
            try fm.copyItem(at: url, to: snapshot)
            guard try SyncBlob.read(snapshot) == blob else { throw SyncProblem("A file changed during sync. Try again.") }
            if parts.count == 1 {
                objects[parts.name] = try await storage.upload(snapshot, name: parts.name, replacing: nil)
                continue
            }
            let input = try FileHandle(forReadingFrom: snapshot)
            defer { try? input.close() }
            for i in 0..<parts.count where objects[parts.name(i)] == nil {
                let file = temp()
                defer { try? fm.removeItem(at: file) }
                try Data().write(to: file)
                let output = try FileHandle(forWritingTo: file)
                defer { try? output.close() }
                try input.seek(toOffset: UInt64(i) * UInt64(SyncParts.size))
                try SyncParts.copy(parts.length(i), from: input, to: output)
                try output.close()
                objects[parts.name(i)] = try await storage.upload(file, name: parts.name(i), replacing: nil)
            }
        }
    }

    private func fetch(_ parts: SyncParts, index: Int, to url: URL) async throws {
        guard let object = objects[parts.name(index)] else { throw SyncNotArrived() }
        try await storage.download(object, to: url)
    }

    private func assemble(_ parts: SyncParts, to destination: URL) async throws {
        try fm.createDirectory(at: partials, withIntermediateDirectories: true)
        let file = partials.appendingPathComponent(parts.name)
        if !fm.fileExists(atPath: file.path) { try Data().write(to: file) }
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        let bytes = try output.seekToEnd()
        if bytes != UInt64(parts.blob.size) {
            let completed = bytes > UInt64(parts.blob.size) ? 0 : Int(bytes / UInt64(SyncParts.size))
            let offset = UInt64(completed) * UInt64(SyncParts.size)
            try output.truncate(atOffset: offset)
            try output.seek(toOffset: offset)
            for i in completed..<parts.count {
                let part = temp()
                defer { try? fm.removeItem(at: part) }
                try await fetch(parts, index: i, to: part)
                guard try part.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(parts.length(i)) else {
                    throw SyncProblem("A cloud transfer part has an unexpected size.")
                }
                let input = try FileHandle(forReadingFrom: part)
                defer { try? input.close() }
                try SyncParts.copy(parts.length(i), from: input, to: output)
            }
        }
        try output.close()
        guard try SyncBlob.read(file) == parts.blob else {
            try fm.removeItem(at: file)
            throw SyncProblem("A downloaded file failed its checksum. The local copy was kept.")
        }
        try fm.moveItem(at: file, to: destination)
    }

    private func download(_ files: [String: SyncBlob], owner: UUID?, space: SaveSpace = .ordinary) async throws -> URL {
        let folder = temp()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for (path, blob) in files {
            try Task.checkCancellation()
            guard SyncedGame.safePath(path) else { throw SyncProblem("Invalid file path in the cloud library.") }
            let url = folder.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Inline Mii revisions from earlier builds used the common save namespace.
            let sourceSpace: SaveSpace = space == .miis && missing(blob, owner: owner, space: .miis) ? .ordinary : space
            let parts = SyncParts(name: blobName(blob, owner: owner, space: sourceSpace), blob: blob)
            if parts.count > 1 { try await assemble(parts, to: url) }
            else {
                try await fetch(parts, index: 0, to: url)
                guard try SyncBlob.read(url) == blob else { throw SyncProblem("A downloaded file failed its checksum. The local copy was kept.") }
            }
        }
        return folder
    }

    private func heads(_ key: String, _ slot: String) -> [SaveRevision] {
        let others = catalogs.values.filter { $0.writer != writer }.compactMap { $0.saves[key]?[slot] }
        return SaveRevision.heads(others + [own.saves[key]?[slot]].compactMap { $0 })
    }

    /// A native VMU is identified by its Maple port. Each writer keeps v1 filenames on the wire,
    /// and this client compares the revisions under the filenames its own Flycast session opens.
    private func matchDreamcastVMUs(to games: [String: SyncedGame]) {
        for (id, catalog) in catalogs {
            for (key, group) in catalog.saves {
                guard let target = games[key], let local = target.dreamcastELFName,
                      let remote = catalog.games[key]?.dreamcastELFName, remote != local else { continue }
                var slots = group
                for port in ["A1", "A2", "B1", "B2", "C1", "C2", "D1", "D2"] {
                    let old = "dc-vmu/" + remote + "." + port + ".bin"
                    let new = "dc-vmu/" + local + "." + port + ".bin"
                    // A legacy backup may already contain both names. Preserve both histories.
                    if slots[new] == nil, let revision = slots.removeValue(forKey: old) { slots[new] = revision }
                }
                guard slots != group else { continue }
                catalogs[id]?.saves[key] = slots
                if id == writer {
                    own.saves[key] = slots
                    own.games[key] = target
                }
            }
        }
    }

    private func remember(_ files: SyncFiles) {
        for (key, blob) in files.blobs { localFiles[blob.hash] = files.urls[key] }
    }

    private func record(_ files: [String: SyncBlob], date: Date, key: String, slot: String, parents: [SaveRevision]) -> SaveRevision {
        var clock = SaveRevision.joinedClock(parents)
        clock[writer] = max(clock[writer, default: 0], own.saves[key]?[slot]?.clock[writer] ?? 0) + 1
        return SaveRevision(id: UUID(), writer: writer, deviceName: deviceName, clock: clock, date: date, files: files)
    }

    /// Downloads a single game's ROM files from cloud storage into a staging directory with progress updates.
    func downloadGame(key: String, progress: @MainActor (Double) -> Void) async throws -> (entry: SyncedGame, staging: URL) {
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        try await readCatalogs()
        guard let entry = cloudLibrary[key] else {
            throw SyncProblem("This game is no longer available in Cloud Sync.")
        }
        if entry.files.values.contains(where: { missing($0, owner: nil) }) {
            throw SyncNotArrived()
        }
        let totalBytes = max(1, entry.files.values.reduce(Int64(0)) { $0 + $1.size })
        var completedBytes: Int64 = 0
        await progress(0)

        let staging = fm.temporaryDirectory.appendingPathComponent("texel-ondemand-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            for (path, blob) in entry.files.sorted(by: { $0.key < $1.key }) {
                try Task.checkCancellation()
                guard SyncedGame.safePath(path) else { throw SyncProblem("Invalid file path in the cloud library.") }
                let url = staging.appendingPathComponent(path)
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let parts = SyncParts(name: blobName(blob, owner: nil), blob: blob)
                if parts.count > 1 {
                    try fm.createDirectory(at: onDemandPartials, withIntermediateDirectories: true)
                    let file = onDemandPartials.appendingPathComponent(parts.name)
                    if !fm.fileExists(atPath: file.path) { try Data().write(to: file) }
                    let output = try FileHandle(forWritingTo: file)
                    defer { try? output.close() }
                    let bytes = try output.seekToEnd()
                    let startPart = bytes > UInt64(parts.blob.size) ? 0 : Int(bytes / UInt64(SyncParts.size))
                    let startOffset = UInt64(startPart) * UInt64(SyncParts.size)
                    try output.truncate(atOffset: startOffset)
                    try output.seek(toOffset: startOffset)
                    completedBytes += Int64(startOffset)
                    await progress(min(1, Double(completedBytes) / Double(totalBytes)))
                    for i in startPart..<parts.count {
                        try Task.checkCancellation()
                        let part = temp()
                        defer { try? fm.removeItem(at: part) }
                        try await fetch(parts, index: i, to: part)
                        let partLen = parts.length(i)
                        guard try part.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(partLen) else {
                            throw SyncProblem("A cloud transfer part has an unexpected size.")
                        }
                        let input = try FileHandle(forReadingFrom: part)
                        defer { try? input.close() }
                        try SyncParts.copy(partLen, from: input, to: output)
                        completedBytes += partLen
                        await progress(min(1, Double(completedBytes) / Double(totalBytes)))
                    }
                    try output.close()
                    guard try SyncBlob.read(file) == parts.blob else {
                        try? fm.removeItem(at: file)
                        throw SyncProblem("A downloaded file failed its checksum. The local copy was kept.")
                    }
                    try fm.moveItem(at: file, to: url)
                } else {
                    try await fetch(parts, index: 0, to: url)
                    guard try SyncBlob.read(url) == blob else {
                        throw SyncProblem("A downloaded file failed its checksum. The local copy was kept.")
                    }
                    completedBytes += blob.size
                    await progress(min(1, Double(completedBytes) / Double(totalBytes)))
                }
            }
            try? fm.removeItem(at: scratch)
            await progress(1)
            return (entry, staging)
        } catch {
            try? fm.removeItem(at: staging)
            try? fm.removeItem(at: scratch)
            throw error
        }
    }

    /// `cloudSourced`: library games downloaded from one of the player's cloud game folders (`CloudGames`). Their
    /// saves sync as usual; their own files are already in the cloud, so they aren't uploaded or offered to other
    /// devices a second time.
    func run(store: LibraryStore, games: [Game], restoreRemoved: Bool, choice: SyncChoice?, cloudSourced: Set<UUID> = [],
             status: @MainActor (String) -> Void) async throws -> [SyncConflict] {
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratch) }
        try await readCatalogs()
        report.otherDevices = Set(catalogs.keys).subtracting([writer]).count
        let original = own
        // A game's own files go up after its saves: a large disc must not hold back a battery save, on the
        // first sync of a big library or when the app has only a few seconds in the background.
        var romUploads: [(title: String, files: SyncFiles)] = []
        var library = cloudLibrary
        if onDemandGames {
            // Games listed by another device's catalog are in the cloud; the TV may free their files and download
            // them again (TVStorage.canDownloadAgain).
            TVStorage.rememberCloudGameKeys(Set(catalogs.filter { $0.key != writer }.values.flatMap { $0.cloudGames.keys }))
        }
        var ids: [String: UUID] = [:]
        var local: [String: [String: SyncFiles]] = [:]
        let existing = Set(games.map(\.id))
        for game in games where !game.isDemo {
            await status(String(format: "Checking %@".localized, game.displayTitle))
            // On Apple TV (onDemandGames), games whose ROM folder was evicted or not yet downloaded stay
            // linked by their stored `syncKey` so their saves continue to sync without touching disk ROMs.
            let localCached = TVStorage.isGameCached(game, in: disk.games, fm: fm)
            if onDemandGames && !localCached {
                if let key = game.syncKey, library[key] != nil {
                    if disk.journal.installed[key] != game.id { disk.journal.seen[key] = nil }
                    ids[key] = game.id
                    disk.journal.installed[key] = game.id
                    local[key] = try disk.slots(for: game.id)
                }
                continue
            }
            let (scanned, files) = try disk.rom(game)
            remember(files)
            var entry = scanned
            // Independent imports match by contents. Preserve a deliberate second library entry
            // and its separate battery/slot namespace when this device has two copies of one ROM.
            entry.copyID = game.syncCopyID
            let reserved = disk.journal.installed[entry.key].map { $0 != game.id && existing.contains($0) } ?? false
            if ids[entry.key] != nil || reserved {
                entry.copyID = game.id
            }
            if let copyID = entry.copyID, copyID != game.syncCopyID {
                try await MainActor.run {
                    try Task.checkCancellation()
                    try store.markSyncCopy(copyID, for: game.id)
                }
            }
            let key = entry.key
            if game.syncKey != key {
                try await MainActor.run {
                    try Task.checkCancellation()
                    try store.markSyncKey(key, for: game.id)
                }
            }
            let fromCloudFolder = cloudSourced.contains(game.id)
            if !fromCloudFolder, syncsGames, files.blobs.values.contains(where: { missing($0, owner: nil) }) {
                romUploads.append((game.displayTitle, files))
            }
            if !fromCloudFolder, library[key] == nil {
                own.games[key] = entry
                library[key] = entry
            }
            if entry.dreamcastELFName != nil { library[key] = entry }
            if disk.journal.installed[key] != game.id { disk.journal.seen[key] = nil }
            ids[key] = game.id
            disk.journal.installed[key] = game.id
            local[key] = try disk.slots(for: game.id)
            local[key]?.values.forEach(remember)
        }
        try disk.saveJournal()
        var downloads: [String: SyncedGame] = [:]
        // Sync games off: other devices' games stay where they are. Not downloaded, not waited for, and not counted
        // as removed from this device.
        for (key, entry) in library where ids[key] == nil && syncsGames {
            if disk.journal.installed[key] != nil && !restoreRemoved {
                report.removedGames += 1
                continue
            }
            downloads[key] = entry
            if let previous = disk.journal.installed[key], !existing.contains(previous) {
                local[key] = try disk.slots(for: previous)
            } else {
                disk.journal.seen[key] = nil
                local[key] = [:]
            }
        }
        matchDreamcastVMUs(to: library)
        local[SyncSlot.consoleKey] = try disk.consoleSlots()
        local[SyncSlot.consoleKey]?.values.forEach(remember)
        var allSlots: [String: Set<String>] = [:]
        for (key, slots) in local {
            var names = Set(slots.keys)
            for catalog in catalogs.values { if let remote = catalog.saves[key] { names.formUnion(remote.keys) } }
            if let previous = disk.journal.seen[key] { names.formUnion(previous.keys) }
            allSlots[key] = names
            for name in names.sorted() {
                try Task.checkCancellation()
                let space = SaveSpace(slot: name)
                let current = slots[name] ?? SyncFiles()
                let base = disk.journal.seen[key]?[name]
                let versions = heads(key, name)
                let published = own.saves[key]?[name]
                if published?.files == current.blobs,
                   current.blobs.values.contains(where: { missing($0, owner: writer, space: space) }) {
                    try await upload(current.blobs, urls: current.urls, owner: writer, space: space)
                }
                let alreadyPublished = published.map { revision in
                    revision.files == current.blobs && !(base?.includes(revision) ?? false)
                } ?? false
                // An interrupted older build can leave an empty state marker. Keep it
                // distinct from a deletion so a valid cloud copy can restore this slot.
                if current.blobs != base?.files, SyncSlot.valid(name, files: current.blobs, game: key),
                   !current.blobs.isEmpty || base != nil,
                   !alreadyPublished, !versions.contains(where: { $0.files == current.blobs }) {
                    await status(String(format: "Uploading %@".localized, SyncSlot.title(name)))
                    try await upload(current.blobs, urls: current.urls, owner: writer, space: space)
                    own.games[key] = library[key]
                    own.saves[key, default: [:]][name] = record(current.blobs, date: current.blobs.isEmpty ? Date() : current.date,
                                                              key: key, slot: name, parents: [base].compactMap { $0 })
                    report.sent += 1
                }
                if let choice, choice.conflict.game == key, choice.conflict.slot == name {
                    let versions = heads(key, name)
                    guard Set(versions.map(\.id)) == choice.conflict.heads,
                          let selected = versions.first(where: { $0.id == choice.versionID }) else { continue }
                    if selected.writer != writer {
                        let folder = try await download(selected.files, owner: selected.writer, space: space)
                        defer { try? fm.removeItem(at: folder) }
                        let urls = selected.files.keys.reduce(into: [String: URL]()) { $0[$1] = folder.appendingPathComponent($1) }
                        try await upload(selected.files, urls: urls, owner: writer, space: space)
                    }
                    own.games[key] = library[key]
                    own.saves[key, default: [:]][name] = record(selected.files, date: selected.date, key: key, slot: name, parents: versions)
                }
            }
        }
        // All referenced objects exist before publishing. An interrupted pass can safely retry.
        if let revision = own.miis, sidecars[writer]?.miis != revision {
            // A writer upgrading an existing inline backup may have only its old cloud copy.
            // Protect it from an older build retiring an ordinary save with the same digest.
            if revision.files.values.contains(where: { missing($0, owner: writer, space: .miis) }) {
                let folder = try await download(revision.files, owner: writer, space: .miis)
                let urls = revision.files.mapValues { _ in folder.appendingPathComponent("save") }
                try await upload(revision.files, urls: urls, owner: writer, space: .miis)
            }
            let catalog = SyncCatalog(miis: revision)
            try await publish(catalog, named: catalog.miiCatalogName)
            if disk.journal.miiGenerations == nil { disk.journal.miiGenerations = [:] }
            disk.journal.miiGenerations?[writer] = catalog.generation
            try disk.saveJournal()
        }
        if !own.extdata.isEmpty, own.extdata != extdataCatalogs[writer]?.extdata {
            let previous = extdataCatalogs[writer]?.generation ?? 0
            guard previous < UInt64.max - 1 else { throw SyncProblem("This device's Nintendo 3DS catalog is full.") }
            let catalog = own.extdataCatalog(generation: previous + 1)
            try await publish(catalog, named: catalog.extdataName)
            if disk.journal.extdataGenerations == nil { disk.journal.extdataGenerations = [:] }
            disk.journal.extdataGenerations?[writer] = catalog.generation
            try disk.saveJournal()
        }
        if !own.switchSaves.isEmpty, own.switchSaves != switchCatalogs[writer]?.switchSaves {
            let previous = switchCatalogs[writer]?.generation ?? 0
            guard previous < UInt64.max - 1 else { throw SyncProblem("This device's Switch save catalog is full.") }
            let catalog = own.switchCatalog(generation: previous + 1)
            try await publish(catalog, named: catalog.switchName)
            if disk.journal.switchGenerations == nil { disk.journal.switchGenerations = [:] }
            disk.journal.switchGenerations?[writer] = catalog.generation
            try disk.saveJournal()
        }
        if syncsGames { own.localGames = nil } else { listOnlyGamesInTheCloud() }
        if own.ordinary != original.ordinary || ownInlineMiis != nil {
            own.generation += 1
            try await publish(own.ordinary, named: own.name)
            disk.journal.generations[writer] = own.generation
            try disk.saveJournal()
        }
        var conflicts: [SyncConflict] = []
        // One file that hasn't arrived, or fails its checksum, holds back only its own save or game. The first real
        // problem is reported after everything else has been brought in.
        var problem: Error?
        func note(_ error: Error) throws {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            if error is SyncNotArrived { report.waiting += 1 } else if problem == nil { problem = error }
        }
        func apply(_ key: String) async throws {
            for name in allSlots[key, default: []].sorted() {
                try Task.checkCancellation()
                let versions = heads(key, name)
                guard var winner = versions.first else { continue }
                let current = local[key]?[name]?.blobs ?? [:]
                if !versions.allSatisfy({ $0.files == winner.files }) {
                    let title = library[key]?.title ?? "Console storage"
                    conflicts.append(SyncConflict(game: key, slot: name, title: title, versions: versions))
                    if let match = versions.first(where: { $0.files == current }) { disk.journal.seen[key, default: [:]][name] = match }
                    continue
                }
                winner.clock = SaveRevision.joinedClock(versions)
                if winner.files != current {
                    await status(String(format: "Restoring %@".localized, SyncSlot.title(name)))
                    do {
                        let staging = try await download(winner.files, owner: winner.writer, space: SaveSpace(slot: name))
                        defer { try? fm.removeItem(at: staging) }
                        let id = ids[key]
                        let version = winner
                        let installed = try await MainActor.run {
                            try Task.checkCancellation()
                            return try disk.installSlot(name, gameID: id, revision: version, staged: staging)
                        }
                        // A save with no local place yet stays unseen, so a later pass installs it.
                        guard installed else { continue }
                    } catch {
                        // Left unseen: the next pass tries again.
                        try note(error)
                        continue
                    }
                    disk.journal.seen[key, default: [:]][name] = winner
                    report.received += 1
                    try disk.saveJournal()
                } else { disk.journal.seen[key, default: [:]][name] = winner }
            }
        }
        // Apply progress for installed games first. A missing or very large remote disc cannot
        // hold back the publication of a battery save the player just made on this device.
        for key in allSlots.keys.filter({ downloads[$0] == nil }).sorted() { try await apply(key) }
        for (title, files) in romUploads {
            guard syncsGames else { break }
            await status(String(format: "Uploading %@".localized, title))
            do { try await upload(files.blobs, urls: files.urls, owner: nil) } catch { try note(error) }
        }
        for key in allSlots.keys.filter({ downloads[$0] != nil }).sorted() {
            guard let entry = downloads[key] else { continue }
            guard syncsGames else { break }
            if onDemandGames {
                // On Apple TV, index remote games immediately without downloading ROMs until played.
                await status(String(format: "Indexing %@".localized, entry.title))
                do {
                    let previous = disk.journal.installed[key]
                    let game = try await MainActor.run {
                        try Task.checkCancellation()
                        return try store.upsertCloudGame(entry, key: key, reusing: previous)
                    }
                    ids[key] = game.id
                    disk.journal.installed[key] = game.id
                    try disk.saveJournal()
                } catch {
                    try note(error)
                    continue
                }
                try await apply(key)
                continue
            }
            // Another device lists the game before iCloud has brought all of its files here. Its saves
            // wait with it and arrive on the pass that installs it.
            if entry.files.values.contains(where: { missing($0, owner: nil) }) {
                report.waiting += 1
                continue
            }
            await status(String(format: "Downloading %@".localized, entry.title))
            do {
                let staging = try await download(entry.files, owner: nil)
                let previous = disk.journal.installed[key]
                let game = try await MainActor.run {
                    try Task.checkCancellation()
                    return try store.installSyncedGame(entry, from: staging, reusing: previous)
                }
                ids[key] = game.id
                disk.journal.installed[key] = game.id
                try disk.saveJournal()
            } catch {
                try note(error)
                continue
            }
            try await apply(key)
        }
        disk.finishScan()
        try disk.saveJournal()
        // Only retire this installation's superseded save data, after publishing its replacement.
        // ROM objects are shared. No other device ever references this writer's private save blobs in its catalog.
        func references(_ catalog: SyncCatalog) -> Set<String> {
            Set(catalog.saves.values.flatMap { slots in
                slots.flatMap { slot, revision in revision.files.values.map { blobName($0, owner: writer, space: SaveSpace(slot: slot)) } }
            })
        }
        var previous = references(original)
        if let inline = ownInlineMiis { previous.formUnion(inline.files.values.map { blobName($0, owner: writer) }) }
        let retired = previous.subtracting(references(own))
        for object in objects.values where retired.contains(String(object.name.prefix { $0 != "." })) {
            try Task.checkCancellation()
            let suffix = object.name.drop { $0 != "." }
            if suffix.isEmpty || (suffix.hasPrefix(".part-") && Int(suffix.dropFirst(6)) != nil) { try await storage.remove(object) }
        }
        // Keep a half-downloaded disc for the next pass to resume.
        if let problem { throw problem }
        if report.waiting == 0 { try? fm.removeItem(at: partials) }
        return conflicts.sorted { ($0.title, $0.slot) < ($1.title, $1.slot) }
    }
}

extension SyncEngine {
    /// The cloud name `run` gives a file: a game file when `owner` is nil, otherwise that device's copy of a save
    /// file in `slot`. Wii Mii revisions from early builds used the ordinary save names (`legacyMiis`).
    static func cloudName(_ blob: SyncBlob, owner: UUID?, slot: String, legacyMiis: Bool = false) -> String {
        guard let owner else { return "rom-\(blob.hash)" }
        let space = legacyMiis ? SaveSpace.ordinary : SaveSpace(slot: slot)
        return space.rawValue + "\(owner.uuidString)-\(blob.hash)"
    }
}
