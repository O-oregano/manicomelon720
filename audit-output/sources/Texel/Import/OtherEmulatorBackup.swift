import CryptoKit
import Foundation
import UIKit

/// A backup or sync folder from another emulator app: one flat folder of JSON record files (`<Type>-<id>`, holding
/// `type`, `identifier`, `record`, `relationships` and `files`) and the files they own (`<Type>-<id>-<file id>`, in
/// any letter case). Texel reads games, their in-game saves, save states and controller skins from it, so a player
/// moves over in one step. Records are matched by their structure, never by the other app's identifiers.
struct OtherEmulatorBackup {
    struct FileEntry {
        let identifier: String
        let sha1: String?
        let size: Int?
    }

    struct Record {
        let type: String
        let identifier: String
        let fields: [String: Any]
        /// Relationship name to the identifier it points at (`game`, `gameCollection`).
        let relationships: [String: String]
        let files: [FileEntry]
        /// Made from a picked game file alone, whose header didn't say its console or title: the player chooses.
        var needsConsole = false
        var needsTitle = false

        func string(_ key: String) -> String? { fields[key] as? String }
        /// Dates are seconds since 1 January 2001.
        func date(_ key: String) -> Date? { (fields[key] as? Double).map { Date(timeIntervalSinceReferenceDate: $0) } }
        func file(_ identifier: String) -> FileEntry? { files.first { $0.identifier.lowercased() == identifier.lowercased() } }
    }

    let folder: URL
    let records: [Record]
    /// The folder's other files, by lowercased name.
    private let blobs: [String: URL]
    /// Names of the files that couldn't be read (still in the cloud, no permission, a broken link). They stay behind;
    /// everything else is read as usual.
    let unreadable: [String]
    /// When the player picked files rather than the folder: what the picked files bring beyond the records.
    let picked: PickedExtras?

    /// The record files are small JSON documents; anything larger is a game or save.
    static let largestRecord = 4 << 20

    /// Reads the folder. Only a folder that can't be listed at all throws; a file that can't be read goes to
    /// `unreadable`. `items` is the folder's listing when the caller already has it; `progress` gets the files read so far
    /// and the total.
    /// With `picked`, `items` are files the player picked one by one (see `completePicked`).
    init(folder: URL, items: [BackupFolderFiles.Item]? = nil, picked: Bool = false, progress: ((Int, Int) -> Void)? = nil,
         isCancelled: () -> Bool = { false }) throws {
        let items = try items ?? BackupFolderFiles.list(folder)
        var records: [Record] = []
        var blobs: [String: URL] = [:]
        var unreadable: [String] = []
        for (index, item) in items.enumerated() {
            if isCancelled() { break }
            progress?(index, items.count)
            switch Self.read(item) {
            case .record(let record): records.append(record)
            case .blob: blobs[item.name.lowercased()] = item.url
            case .unreadable: unreadable.append(item.name)
            case .skipped: break
            }
        }
        progress?(items.count, items.count)
        self.picked = picked ? Self.completePicked(records: &records, blobs: blobs, pickedNames: items.map(\.name)) : nil
        self.folder = folder
        self.records = records
        self.blobs = blobs
        self.unreadable = unreadable
    }

    private enum ItemKind { case record(Record), blob, unreadable, skipped }

    /// What one file of the folder is. Opening it (through a file coordinator, which downloads it if a cloud app holds
    /// it) is the check that it can be read; a file that opens and isn't a record is a game, save or other file.
    private static func read(_ item: BackupFolderFiles.Item) -> ItemKind {
        if item.isPlaceholder { return .unreadable }
        guard let values = try? item.url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]) else { return .unreadable }
        if values.isDirectory == true { return .skipped }
        var url = item.url
        var size = values.fileSize
        if values.isSymbolicLink == true {
            url = item.url.resolvingSymlinksInPath()
            guard let target = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), target.isRegularFile == true else { return .unreadable }
            size = target.fileSize
        }
        let opened: Bool? = BackupFolderFiles.reading(url) { file in
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            _ = try handle.read(upToCount: 1)
            return true
        }
        guard opened == true else { return .unreadable }
        if (size ?? 0) <= largestRecord, let record = record(at: url) { return .record(record) }
        return .blob
    }

    /// A record file: a JSON object with a type, an identifier and a list of files.
    static func record(at url: URL) -> Record? {
        guard let data = BackupFolderFiles.reading(url, { file -> Data? in
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            guard try handle.read(upToCount: 1) == Data("{".utf8) else { return nil }
            return try Data(contentsOf: file)
        }),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String, let identifier = object["identifier"] as? String,
              let files = object["files"] as? [[String: Any]] else { return nil }
        var relationships: [String: String] = [:]
        for (name, value) in object["relationships"] as? [String: Any] ?? [:] {
            if let target = (value as? [String: Any])?["identifier"] as? String { relationships[name] = target }
        }
        return Record(
            type: type, identifier: identifier, fields: object["record"] as? [String: Any] ?? [:],
            relationships: relationships,
            files: files.compactMap { entry in
                guard let id = entry["identifier"] as? String else { return nil }
                return FileEntry(identifier: id, sha1: (entry["sha1Hash"] as? String)?.lowercased(), size: (entry["size"] as? NSNumber)?.intValue)
            })
    }

    /// Where the record's file `identifier` is, if it is in the folder.
    func blob(_ record: Record, _ identifier: String) -> URL? {
        blobs["\(record.type)-\(record.identifier)-\(identifier)".lowercased()]
    }

    func records(ofType type: String) -> [Record] { records.filter { $0.type == type } }

    /// The folder looks like such a backup: it holds game, save or state records.
    var isBackup: Bool { records.contains { ["Game", "GameSave", "SaveState"].contains($0.type) } }

    /// The console a game collection stands for, from the last part of its identifier ("….gba").
    static func system(collection: String?, fileName: String?) -> GameSystem? {
        guard let last = collection?.split(separator: ".").last?.lowercased() else { return nil }
        switch last {
        case "nes": return .nes
        case "snes": return .snes
        case "n64": return .n64
        case "gba": return .gba
        case "gb": return .gb
        // One collection holds both; the file's extension tells them apart, as when the game is added to Texel.
        case "gbc": return fileName.map { ($0 as NSString).pathExtension.lowercased() } == "gb" ? .gb : .gbc
        case "ds", "nds": return .nds
        case "genesis", "megadrive", "md": return .genesis
        default: return nil
        }
    }

    // MARK: Checks

    static func sha1(of url: URL) -> String? {
        BackupFolderFiles.reading(url) { file in
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var hasher = Insecure.SHA1()
            while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }
    }

    static func sha1(of data: Data) -> String {
        Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The file is there and has the size its record lists, and with `checksum` also its SHA-1. Saves, states and
    /// skins are checked by size only: a sync can leave a newer file beside an older record (seen in a real folder),
    /// and that file is the player's latest save. Games are checked by checksum, which is also their identity.
    static func verified(_ url: URL, _ entry: FileEntry, checksum: Bool = false) -> Data? {
        guard let data = BackupFolderFiles.data(url) else { return nil }
        if let size = entry.size, size != data.count { return nil }
        if checksum, let expected = entry.sha1, expected != Self.sha1(of: data) { return nil }
        return data
    }
}

// MARK: - What the folder holds and what Texel will do with it

struct BackupInventory {
    struct GameItem: Identifiable {
        var id: String { sha1 }
        let sha1: String
        var title: String
        var system: GameSystem
        var fileExtension: String
        let rom: URL
        let entry: OtherEmulatorBackup.FileEntry
        let artwork: URL?
        /// The same game already in Texel's library (same ROM checksum).
        var existing: Game?
        /// A game file picked alone whose header didn't name its console or title: the player chooses before importing.
        var needsSystem = false
        var needsTitle = false
        /// The player chose the console (for `needsSystem`).
        var systemChosen = false
    }

    enum SaveVerdict: Equatable {
        case willImport
        /// Its game isn't in the folder or the library.
        case noGame
        /// A Game Boy save taken from a save state, replaced by the game's own save record.
        case superseded
        case cannotUse(String)
    }

    struct SaveItem: Identifiable {
        let id: String
        let gameSHA1: String
        var system: GameSystem?
        let blob: URL?
        let entry: OtherEmulatorBackup.FileEntry?
        let date: Date?
        /// Taken from a Game Boy save state rather than a save record.
        let fromState: Bool
        var verdict: SaveVerdict
        /// The library game the player chose for a picked save whose game Texel couldn't find.
        var chosenGame: Game?
    }

    enum StateVerdict: Equatable {
        case willImport
        case noGame
        case cannotLoad(String)
    }

    struct StateItem: Identifiable {
        let id: String
        let gameSHA1: String
        let gameTitle: String
        let system: GameSystem?
        let blob: URL
        let entry: OtherEmulatorBackup.FileEntry?
        let thumbnail: URL?
        let date: Date?
        let engine: OtherEmulatorState.Engine?
        var verdict: StateVerdict
    }

    struct SkinItem: Identifiable {
        let id: String
        let name: String
        let fileName: String
        let blob: URL
        let entry: OtherEmulatorBackup.FileEntry
    }

    var games: [GameItem] = []
    var saves: [SaveItem] = []
    var states: [StateItem] = []
    var skins: [SkinItem] = []
    /// DS BIOS and firmware files (`bios7`, `bios9`, `firmware`), optional.
    var dsSystemFiles: [(name: String, blob: URL, entry: OtherEmulatorBackup.FileEntry)] = []
    /// Library games that saves or states point at although the folder doesn't hold the game itself.
    var librarySaveTargets: [String: Game] = [:]
    /// Records Texel leaves alone, by kind: controller mappings, cheats, clock data, games of other consoles.
    var leftOut: [String: Int] = [:]
    /// The files that couldn't be read, one line each: the file's name, after its game's title when it belongs to one.
    var unreadable: [String] = []
    /// The player picked files rather than the folder.
    var isPicked = false
    /// Picked files that bring nothing on their own, and why.
    var pickNotes: [(file: String, why: String)] = []
    /// How many of the folder's files iCloud Drive hasn't brought to the device; they are among `unreadable`.
    var stillInCloud = 0
    /// Save states picked without their record, for the single save-state import.
    var pickedStates: [URL] = []

    /// Games and saves still waiting for the player's choice of console, title or game.
    var needsChoices: Bool {
        games.contains {
            $0.existing == nil && (($0.needsSystem && !$0.systemChosen) || ($0.needsTitle && $0.title.trimmingCharacters(in: .whitespaces).isEmpty))
        }
    }

    /// Something the Import button would bring over.
    var hasWork: Bool {
        games.contains { $0.existing == nil } || saves.contains { $0.verdict == .willImport }
            || states.contains { $0.verdict == .willImport } || !skins.isEmpty || !dsSystemFiles.isEmpty
            || games.contains { $0.existing != nil }
    }

    var systems: [GameSystem] {
        let all = Set(games.filter { !$0.needsSystem || $0.systemChosen }.map(\.system) + saves.compactMap(\.system) + states.compactMap(\.system))
        return GameSystem.allCases.filter { all.contains($0) }
    }

    /// Reads the folder and decides, item by item, what the import will do. `library` is the current library with
    /// each game's ROM checksum (`LibraryChecksums`).
    static func make(_ backup: OtherEmulatorBackup, library: [String: Game], isCancelled: () -> Bool = { false }) -> BackupInventory {
        var inventory = BackupInventory()
        var gameRecords: [String: OtherEmulatorBackup.Record] = [:]
        for record in backup.records(ofType: "Game") {
            if isCancelled() { return inventory }
            let ids = Set(record.files.map { $0.identifier.lowercased() })
            if !ids.contains("game"), !ids.isDisjoint(with: ["bios7", "bios9", "firmware"]) {
                for name in ["bios7", "bios9", "firmware"] {
                    if let entry = record.file(name), let blob = backup.blob(record, name) { inventory.dsSystemFiles.append((name, blob, entry)) }
                }
                continue
            }
            let fileName = record.string("filename")
            guard let entry = record.file("game"), let rom = backup.blob(record, "game"),
                  let system = OtherEmulatorBackup.system(collection: record.relationships["gameCollection"], fileName: fileName)
                    ?? (record.needsConsole ? CartridgeHeader.consoles.first : nil) else {
                inventory.leftOut["games", default: 0] += 1
                continue
            }
            let sha1 = (entry.sha1 ?? record.identifier).lowercased()
            gameRecords[record.identifier.lowercased()] = record
            let ext = (fileName as NSString?)?.pathExtension.lowercased() ?? ""
            inventory.games.append(GameItem(
                sha1: sha1, title: record.needsTitle ? "" : record.string("name") ?? (fileName ?? sha1), system: system,
                fileExtension: ext.isEmpty ? Self.defaultExtension(system) : ext, rom: rom, entry: entry,
                artwork: backup.blob(record, "artwork"), existing: library[sha1],
                needsSystem: record.needsConsole, needsTitle: record.needsTitle))
        }
        func game(_ sha1: String) -> (title: String, system: GameSystem)? {
            if let item = inventory.games.first(where: { $0.sha1 == sha1 }) { return (item.title, item.system) }
            if let existing = library[sha1] {
                inventory.librarySaveTargets[sha1] = existing
                return (existing.displayTitle, existing.system)
            }
            return nil
        }

        for record in backup.records(ofType: "GameSave") {
            if isCancelled() { return inventory }
            let sha1 = (record.relationships["game"] ?? record.identifier).lowercased()
            let target = game(sha1)
            if record.file("gameTimeSave") != nil { inventory.leftOut["clock", default: 0] += 1 }
            let entry = record.file("gameSave")
            let blob = entry.flatMap { _ in backup.blob(record, "gameSave") }
            var verdict = SaveVerdict.willImport
            if target == nil { verdict = .noGame }
            else if blob == nil { verdict = .cannotUse("The save file is missing from the folder.".localized) }
            inventory.saves.append(SaveItem(id: record.identifier, gameSHA1: sha1, system: target?.system, blob: blob, entry: entry,
                                            date: record.date("modifiedDate"), fromState: false, verdict: verdict))
        }

        var newestGameBoyState: [String: (date: Date, index: Int)] = [:]
        for record in backup.records(ofType: "SaveState") {
            if isCancelled() { return inventory }
            guard let blob = backup.blob(record, "saveState") else { continue }
            let sha1 = (record.relationships["game"] ?? "").lowercased()
            let target = game(sha1)
            let state = BackupFolderFiles.data(blob).flatMap(OtherEmulatorState.read)
            var verdict = StateVerdict.willImport
            if target == nil { verdict = .noGame }
            else if let state {
                switch state.content {
                case .state:
                    if !state.engine.systems.contains(target!.system) || LibretroCore.Kind.forSystem(target!.system) != state.engine.texelCore {
                        verdict = .cannotLoad("Texel’s engine for this console can’t open this save state.".localized)
                    }
                case .otherVersion(let found):
                    verdict = .cannotLoad(String(format: "Made with version %@ of %@, which Texel’s engine can’t read.".localized, found, state.engine.name))
                case .otherLayout:
                    verdict = .cannotLoad(String(format: "Made with a different build of %@ that lays its states out differently.".localized, state.engine.name))
                case .damaged:
                    verdict = .cannotLoad("Damaged or incomplete.".localized)
                case .inGameSave, .nothingToTake:
                    verdict = .cannotLoad(String(format: "Made with %@, a different engine from Texel’s for this console.".localized, state.engine.name))
                }
            } else {
                verdict = .cannotLoad("Texel doesn’t recognize this kind of save state.".localized)
            }
            let item = StateItem(id: record.identifier, gameSHA1: sha1, gameTitle: target?.title ?? "", system: target?.system, blob: blob,
                                 entry: record.file("saveState"), thumbnail: backup.blob(record, "thumbnail"),
                                 date: record.date("modifiedDate") ?? record.date("creationDate"), engine: state?.engine, verdict: verdict)
            inventory.states.append(item)
            // A Game Boy, Game Boy Advance or Super Nintendo state from another engine also holds the game's own save;
            // the newest one stands in when there is no save record.
            if let state, state.hasInGameSave, target != nil {
                let date = item.date ?? .distantPast
                if (newestGameBoyState[sha1]?.date ?? .distantPast) <= date { newestGameBoyState[sha1] = (date, inventory.states.count - 1) }
            }
        }
        for (sha1, newest) in newestGameBoyState {
            let state = inventory.states[newest.index]
            let hasRecord = inventory.saves.contains { $0.gameSHA1 == sha1 && !$0.fromState && $0.verdict == .willImport }
            inventory.saves.append(SaveItem(id: "state-" + state.id, gameSHA1: sha1, system: state.system, blob: state.blob, entry: state.entry,
                                            date: state.date, fromState: true, verdict: hasRecord ? .superseded : .willImport))
        }

        for record in backup.records(ofType: "ControllerSkin") {
            guard let entry = record.file("skin"), let blob = backup.blob(record, "skin") else { continue }
            let fileName = record.string("filename") ?? (record.identifier + ".zip")
            inventory.skins.append(SkinItem(id: record.identifier, name: record.string("name") ?? record.identifier, fileName: fileName, blob: blob, entry: entry))
        }
        for type in ["GameControllerInputMapping", "Cheat"] {
            let count = backup.records(ofType: type).count
            if count > 0 { inventory.leftOut[type == "Cheat" ? "cheats" : "mappings", default: 0] += count }
        }
        inventory.games.sort { ($0.system.rawValue, $0.title) < ($1.system.rawValue, $1.title) }
        if let picked = backup.picked {
            inventory.isPicked = true
            inventory.pickNotes = picked.notes
            inventory.pickedStates = picked.states
        }
        inventory.unreadable = backup.unreadable.map { name in
            let lowered = name.lowercased()
            let game = backup.records(ofType: "Game").first { lowered.hasPrefix("game-\($0.identifier.lowercased())-") }
            return game?.string("name").map { "\($0): \(name)" } ?? name
        }
        return inventory
    }

    static func defaultExtension(_ system: GameSystem) -> String {
        switch system {
        case .nes: "nes"
        case .snes: "sfc"
        case .n64: "z64"
        case .gba: "gba"
        case .gb: "gb"
        case .gbc: "gbc"
        case .nds: "nds"
        case .genesis: "md"
        default: "bin"
        }
    }
}

// MARK: - Library checksums

enum LibraryChecksums {
    /// Each library game of these consoles by the SHA-1 of its ROM file.
    static func sha1Index(_ games: [Game], fileURL: (Game) -> URL, systems: Set<GameSystem>, isCancelled: () -> Bool = { false }) -> [String: Game] {
        var index: [String: Game] = [:]
        for game in games where systems.contains(game.system) {
            if isCancelled() { break }
            if let sha1 = OtherEmulatorBackup.sha1(of: fileURL(game)), index[sha1] == nil { index[sha1] = game }
        }
        return index
    }
}

// MARK: - Writing saves

enum BackupSaveWriter {
    enum Outcome: Equatable {
        case written
        case alreadyThere
        /// Texel's save is newer than the one in the folder.
        case keptNewer
        case cannotUse(String)
    }

    /// Texel's Nintendo 64 engine (mupen64plus-libretro-nx, libretro/libretro_memory.h) keeps every kind of cartridge
    /// save in one block: EEPROM (0x800), four controller paks (0x8000 each), SRAM (0x8000), then FlashRAM (0x20000).
    enum N64Layout {
        static let eeprom = 0..<0x800
        static let sram = 0x20800..<0x28800
        static let flash = 0x28800..<0x48800
        static let size = 0x48800
    }

    /// Where Texel keeps the game's in-game save. The DS engine keeps its own file, named after the ROM, in System.
    static func destination(for game: Game, support: URL) -> URL {
        if game.system == .nds {
            let base = ((game.fileName as NSString).lastPathComponent as NSString).deletingPathExtension
            return support.appendingPathComponent("System", isDirectory: true).appendingPathComponent(base + ".sav")
        }
        return SaveStateStore.batterySaveURL(for: game.id)
    }

    /// The bytes Texel's engine for the console reads, made from the other app's save. `existing` is Texel's current
    /// save, which a Nintendo 64 save is merged into.
    static func converted(_ save: Data, system: GameSystem, romHeader: Data?, existing: Data?) -> Result<Data, BackupSaveError> {
        switch system {
        case .n64:
            let base = existing.flatMap { $0.count == N64Layout.size ? $0 : nil }
            switch save.count {
            case 512, 2048:
                // EEPROM comes first, so it can go in alone; the engine keeps the rest of its block as it is.
                guard var block = base else { return .success(save) }
                block.replaceSubrange(N64Layout.eeprom.lowerBound..<save.count, with: save)
                return .success(block)
            case 0x8000, 0x20000:
                guard var block = base else { return .failure(.startN64GameFirst) }
                let range = save.count == 0x8000 ? N64Layout.sram : N64Layout.flash
                block.replaceSubrange(range, with: save)
                return .success(block)
            default:
                return .failure(.unknownSize)
            }
        case .gb, .gbc:
            guard let romHeader, let cartridge = GameBoyCartridgeSave(romHeader: romHeader) else { return .success(save) }
            switch cartridge {
            case .none: return .failure(.noSaveMemory)
            case .otherLayout: return .failure(.otherLayout)
            case .bytes: return cartridge.fit(save).map { .success($0) } ?? .failure(.wrongSize)
            }
        case .snes:
            // From a Snes9x state the save is the engine's whole 128 KB block; a save file is already the right size.
            return .success(SNESCartridgeSave.fit(save, romHeader: romHeader))
        default:
            return .success(save)
        }
    }

    /// Writes `save` (from the folder, dated `date`) as the game's in-game save unless Texel's own is newer.
    static func write(_ save: Data, date: Date?, for game: Game, romHeader: Data?, support: URL) -> Outcome {
        let fm = FileManager.default
        let target = destination(for: game, support: support)
        let existing = try? Data(contentsOf: target)
        let bytes: Data
        switch converted(save, system: game.system, romHeader: romHeader, existing: existing) {
        case .success(let data): bytes = data
        case .failure(let problem): return .cannotUse(problem.localizedDescription)
        }
        if let existing {
            if existing == bytes || (bytes.count < existing.count && existing.prefix(bytes.count) == bytes) { return .alreadyThere }
            let modified = (try? target.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, let date, modified > date { return .keptNewer }
        }
        do {
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: target, options: .atomic)
            return .written
        } catch {
            return .cannotUse(error.localizedDescription)
        }
    }
}

enum BackupSaveError: LocalizedError, Equatable {
    case startN64GameFirst, unknownSize, noSaveMemory, otherLayout, wrongSize

    var errorDescription: String? {
        switch self {
        case .startN64GameFirst: "Start this game once in Texel, close it, then import again: Texel then has the save file this save goes into.".localized
        case .unknownSize: "Texel doesn’t know this kind of save.".localized
        case .noSaveMemory: "The game has no in-game save memory.".localized
        case .otherLayout: "Texel can’t convert this cartridge’s save yet.".localized
        case .wrongSize: "The save is a different size from the game’s save memory.".localized
        }
    }
}
