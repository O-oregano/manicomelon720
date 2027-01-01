import Foundation
import SWCompression

/// Save states that other emulator apps export (often named `.svs`), recognized by their bytes rather than their name.
///
/// A save state is the engine's own memory dump, so only the same engine can load it. When the state comes from the
/// engine Texel uses for that console (and a version Texel's engine reads), it becomes a new save slot. Gambatte's
/// Game Boy states, VBA-M's Game Boy Advance states and Snes9x's Super Nintendo states come from different engines
/// than Texel's, but each keeps a copy of the cartridge's save memory, so Texel takes that out and offers it as the
/// game's in-game save: the player continues from the last time they saved inside the game.
///
/// The readers here were written for Texel from the formats' public descriptions; no engine code is included.
/// Formats and where each is described:
/// - Gambatte (GPL-2.0, libgambatte/src/statesaver.cpp): bytes 00 01, a 24-bit big-endian thumbnail length and
///   thumbnail, then fields of `label NUL`, a 24-bit big-endian length and the data. `sram` is the cartridge RAM.
/// - mGBA (MPL-2.0, src/gb/serialize.c, src/gba/serialize.c): a little-endian magic-plus-version word first,
///   0x00400000 + version for Game Boy and 0x01000000 + version for Game Boy Advance.
/// - melonDS (GPL-3.0, src/Savestate.cpp): "MELN", 16-bit major and minor versions, then the total length (all LE).
/// - Mupen64Plus (GPL-2.0, src/main/savestates.c): "M64+SAVE", a 32-bit big-endian version and the ROM's MD5; files
///   written by the desktop engine are gzip-compressed.
/// - Snes9x (src/snapshot.cpp): "#!s9xsnp:" and a four-digit version, often gzip-compressed. Then blocks of a
///   three-letter name, ":", a six-digit length, ":" and the data; `SRA` is the cartridge RAM, always 128 KB long.
/// - Nestopia (source/core/NstMachine.cpp): the chunk id "NST" 0x1A.
/// - Genesis Plus GX (core/state.h): the text "GENPLUS-GX" and its version.
/// - VBA-M (GPL-2.0, src/core/gba/gba.cpp, CPUWriteState): gzip-compressed; inside, a 32-bit little-endian version and the
///   game's 12-character title from the ROM header. Further in: the EEPROM (its size, then 8 KB of data), then the
///   flash state (two words, its size, its bank) and 128 KB of flash memory, which also serves as the cartridge RAM.
struct OtherEmulatorState: Equatable {
    enum Engine: String, CaseIterable {
        case gambatte, mgbaGameBoy, mgbaAdvance, melonDS, mupen64Plus, snes9x, nestopia, genesisPlusGX, vbam

        /// The engine's own name, shown to the player.
        var name: String {
            switch self {
            case .gambatte: "Gambatte"
            case .mgbaGameBoy, .mgbaAdvance: "mGBA"
            case .melonDS: "melonDS"
            case .mupen64Plus: "Mupen64Plus"
            case .snes9x: "Snes9x"
            case .nestopia: "Nestopia"
            case .genesisPlusGX: "Genesis Plus GX"
            case .vbam: "VBA-M"
            }
        }

        /// The consoles whose games the state can belong to.
        var systems: [GameSystem] {
            switch self {
            case .gambatte, .mgbaGameBoy: [.gb, .gbc]
            case .mgbaAdvance, .vbam: [.gba]
            case .melonDS: [.nds]
            case .mupen64Plus: [.n64]
            case .snes9x: [.snes]
            case .nestopia: [.nes]
            case .genesisPlusGX: [.genesis]
            }
        }

        /// The Texel core that writes this engine's states, or nil when Texel plays these consoles with another engine.
        var texelCore: LibretroCore.Kind? {
            switch self {
            case .mgbaGameBoy, .mgbaAdvance: .mgba
            case .melonDS: .melonds
            case .mupen64Plus: .mupen
            case .gambatte, .snes9x, .nestopia, .genesisPlusGX, .vbam: nil
            }
        }
    }

    /// What Texel can do with the state.
    enum Content: Equatable {
        /// The cartridge's own save memory, taken out of a state from a different engine. May be empty (all 0 or 0xFF).
        case inGameSave(Data)
        /// A state Texel's engine for the console loads, ready for a save slot.
        case state(Data)
        /// Texel's engine for the console, but a version it can't read.
        case otherVersion(found: String)
        /// A different engine whose states keep no separate copy of the game's save.
        case nothingToTake
        /// The file starts like this engine's states but is cut short or damaged.
        case damaged
        /// Texel's engine and version, but a build that lays the state out differently, so it can't be loaded.
        case otherLayout
    }

    let engine: Engine
    let content: Content

    /// Files larger than this aren't read: no state from the consoles above comes near it.
    static let maximumSize = 256 << 20

    // MARK: Recognizing a file

    /// Reads the file's bytes and says what kind of state it is, or nil when it isn't one Texel knows.
    static func read(_ data: Data) -> OtherEmulatorState? {
        if let found = recognize(data) { return found }
        // Some engines write their states gzip-compressed; look inside.
        guard data.starts(with: [0x1F, 0x8B]), data.count <= 64 << 20,
              let inner = try? GzipArchive.unarchive(archive: data), inner.count <= maximumSize else { return nil }
        if let found = recognize(inner) { return found }
        if isVBAM(inner) {
            return OtherEmulatorState(engine: .vbam, content: VBAMState.inGameSave(inner).map { .inGameSave($0) } ?? .nothingToTake)
        }
        return nil
    }

    /// The cheap check the import routes use: the first bytes look like a state Texel reads, or the file is named like
    /// one (so an unknown `.svs` still gets a plain answer instead of the game importer's).
    static func isCandidate(_ url: URL) -> Bool {
        if url.pathExtension.lowercased() == "svs" { return true }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 64)) ?? Data()
        return engine(fromHead: head) != nil
    }

    /// The engine the first bytes point to. Gzip-compressed files aren't opened here.
    static func engine(fromHead head: Data) -> Engine? {
        let bytes = [UInt8](head.prefix(64))
        if bytes.starts(with: Array("MELN".utf8)) { return .melonDS }
        if bytes.starts(with: Array("M64+SAVE".utf8)) { return .mupen64Plus }
        if bytes.starts(with: Array("#!s9xsnp".utf8)) { return .snes9x }
        if bytes.starts(with: Array("NST".utf8) + [0x1A]) { return .nestopia }
        if bytes.starts(with: Array("GENPLUS-GX".utf8)) { return .genesisPlusGX }
        if bytes.count >= 4 {
            let word = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            if word & 0xFFFF_FF00 == MGBA.gameBoyMagic { return .mgbaGameBoy }
            if word & 0xFFFF_FF00 == MGBA.advanceMagic { return .mgbaAdvance }
        }
        if GambatteState.looksLikeOne(head) { return .gambatte }
        return nil
    }

    /// VBA-M's state, once decompressed: a small version number, then the ROM header's 12-character game title.
    static func isVBAM(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(16))
        guard bytes.count == 16, (1...32).contains(bytes[0]), bytes[1] == 0, bytes[2] == 0, bytes[3] == 0 else { return false }
        let title = bytes[4..<16]
        return title.allSatisfy { (0x20...0x7E).contains($0) || $0 == 0 } && title.prefix(4).allSatisfy { (0x20...0x7E).contains($0) }
    }

    private static func recognize(_ data: Data) -> OtherEmulatorState? {
        // A Gambatte state with a thumbnail of another size: only a full read tells.
        let fullGambatte = data.count > 2 && data[data.startIndex] == 0 && data[data.startIndex + 1] == 1 && (try? GambatteState(data)) != nil
        guard let engine = engine(fromHead: data.prefix(64)) ?? (fullGambatte ? .gambatte : nil) else { return nil }
        return OtherEmulatorState(engine: engine, content: content(of: data, engine: engine))
    }

    private static func content(of data: Data, engine: Engine) -> Content {
        let bytes = [UInt8](data.prefix(64))
        switch engine {
        case .gambatte:
            guard let state = try? GambatteState(data), let sram = state.field("sram") else { return .damaged }
            return .inGameSave(sram)
        case .mgbaGameBoy, .mgbaAdvance:
            let word = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            let advance = engine == .mgbaAdvance
            let version = word & 0xFF
            guard data.count >= (advance ? MGBA.advanceStateSize : MGBA.gameBoyStateSize) else { return .damaged }
            guard version <= (advance ? MGBA.advanceVersion : MGBA.gameBoyVersion) else { return .otherVersion(found: "\(version)") }
            return .state(data)
        case .melonDS:
            guard data.count >= 16 else { return .damaged }
            let major = UInt16(bytes[4]) | UInt16(bytes[5]) << 8
            let minor = UInt16(bytes[6]) | UInt16(bytes[7]) << 8
            let length = UInt32(bytes[8]) | UInt32(bytes[9]) << 8 | UInt32(bytes[10]) << 16 | UInt32(bytes[11]) << 24
            guard major == MelonDS.major, minor <= MelonDS.minor else { return .otherVersion(found: "\(major).\(minor)") }
            guard Int(length) == data.count else { return .damaged }
            // Builds of melonDS that share a version number can still lay sections out differently (a build that keeps
            // 16 MB of main RAM writes a far larger NDSG), and Texel's engine doesn't check; such a state hangs the game.
            guard MelonDS.sectionsMatch(data) else { return .otherLayout }
            return .state(data)
        case .mupen64Plus:
            guard data.count > 44 else { return .damaged }
            let version = UInt32(bytes[8]) << 24 | UInt32(bytes[9]) << 16 | UInt32(bytes[10]) << 8 | UInt32(bytes[11])
            guard version >> 16 == Mupen64Plus.version >> 16, version <= Mupen64Plus.version else {
                return .otherVersion(found: "\(version >> 16).\(version >> 8 & 0xFF)")
            }
            return .state(data)
        case .snes9x:
            return Snes9xState.cartridgeRAM(data).map { .inGameSave($0) } ?? .nothingToTake
        case .nestopia, .genesisPlusGX, .vbam:
            return .nothingToTake
        }
    }

    /// The state holds the game's own save and the game was saved at least once in it.
    var hasInGameSave: Bool {
        guard case .inGameSave(let save) = content else { return false }
        return save.contains { $0 != 0xFF } && save.contains { $0 != 0 }
    }

    // MARK: Texel's engines

    /// mGBA 0.10.5 (Tools/build_core_mgba.sh): the newest state versions it reads and its state sizes.
    enum MGBA {
        static let gameBoyMagic: UInt32 = 0x0040_0000
        static let gameBoyVersion: UInt32 = 3
        static let gameBoyStateSize = 0x11800
        static let advanceMagic: UInt32 = 0x0100_0000
        static let advanceVersion: UInt32 = 7
        static let advanceStateSize = 0x61000
    }

    /// libretro melonDS at 4081e83 (Tools/build_core_classic.sh): SAVESTATE_MAJOR 9, SAVESTATE_MINOR 0. A state with
    /// another major version, or a newer minor one, can't be read by it.
    enum MelonDS {
        static let major: UInt16 = 9
        static let minor: UInt16 = 0
        /// Section sizes that don't depend on the game, as Texel's engine writes them: the console's own state with
        /// 4 MB of main RAM (NDSG) and the GBA slot (GBAC). Measured from a state Texel's engine made.
        static let fixedSections: [String: UInt32] = ["NDSG": 4_293_329, "GBAC": 20]

        /// Walks the sections (a 16-byte header each: magic, then the section's length including the header).
        static func sectionsMatch(_ data: Data) -> Bool {
            let bytes = [UInt8](data)
            var offset = 16
            var seen: [String: UInt32] = [:]
            while offset + 16 <= bytes.count {
                let magic = String(decoding: bytes[offset..<(offset + 4)], as: UTF8.self)
                let length = UInt32(bytes[offset + 4]) | UInt32(bytes[offset + 5]) << 8 | UInt32(bytes[offset + 6]) << 16 | UInt32(bytes[offset + 7]) << 24
                guard length >= 16, offset + Int(length) <= bytes.count else { return false }
                seen[magic] = length
                offset += Int(length)
            }
            return fixedSections.allSatisfy { seen[$0.key] == $0.value }
        }
    }

    /// mupen64plus-libretro-nx at 15bada8 (Tools/build_core_classic.sh): state version 1.9. It reads 1.x up to that.
    enum Mupen64Plus {
        static let version: UInt32 = 0x0001_0900
    }
}

// MARK: - Gambatte

/// A Gambatte save state, read field by field.
struct GambatteState {
    enum Problem: Error, Equatable {
        /// Not a Gambatte state: the first bytes are wrong.
        case notGambatte
        /// The file ends inside the thumbnail or a field.
        case truncated
        /// A label isn't a label, a field is repeated, or the state lacks the fields every state has.
        case corrupt
    }

    /// Each field's label and where its data lies in `data`.
    private(set) var fields: [String: Range<Int>] = [:]
    private let data: Data

    /// Labels are a few letters and digits (`pc`, `sram`, `huc3ram`, `edM0tim`); the longest is 7.
    private static let longestLabel = 15

    init(_ data: Data) throws {
        let data = Data(data)  // start index 0
        self.data = data
        let bytes = [UInt8](data)
        guard bytes.count >= 5, bytes[0] == 0, bytes[1] == 1 else { throw Problem.notGambatte }
        let thumbnail = Self.length24(bytes, at: 2)
        var at = 5 + thumbnail
        guard at <= bytes.count else { throw Problem.truncated }
        while at < bytes.count {
            var end = at
            while end < bytes.count, bytes[end] != 0 {
                guard end - at < Self.longestLabel, Self.isLabelCharacter(bytes[end]) else { throw Problem.corrupt }
                end += 1
            }
            guard end < bytes.count else { throw Problem.truncated }
            guard end > at else { throw Problem.corrupt }
            let label = String(decoding: bytes[at..<end], as: UTF8.self)
            guard end + 4 <= bytes.count else { throw Problem.truncated }
            let length = Self.length24(bytes, at: end + 1)
            let start = end + 4
            guard start + length <= bytes.count else { throw Problem.truncated }
            guard fields[label] == nil else { throw Problem.corrupt }
            fields[label] = start..<(start + length)
            at = start + length
        }
        // Every Gambatte state holds the CPU's registers and the cartridge RAM field (empty when there is no RAM).
        guard fields["pc"] != nil, fields["sp"] != nil, fields["sram"] != nil else { throw Problem.corrupt }
    }

    func field(_ label: String) -> Data? {
        fields[label].map { data.subdata(in: $0) }
    }

    /// The header, the thumbnail length and the first label look right. Enough to tell a Gambatte state from other
    /// files without reading all of it.
    static func looksLikeOne(_ head: Data) -> Bool {
        let bytes = [UInt8](head)
        guard bytes.count >= 6, bytes[0] == 0, bytes[1] == 1 else { return false }
        let thumbnail = length24(bytes, at: 2)
        // No thumbnail, or a small picture: Gambatte's is 40 x 36 pixels of 4 bytes.
        guard thumbnail == 0 || thumbnail == 40 * 36 * 4 else { return false }
        guard thumbnail == 0 else { return true }
        var end = 5
        while end < bytes.count, bytes[end] != 0 {
            guard end - 5 < longestLabel, isLabelCharacter(bytes[end]) else { return false }
            end += 1
        }
        return end > 5 && end < bytes.count
    }

    private static func isLabelCharacter(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }

    private static func length24(_ bytes: [UInt8], at index: Int) -> Int {
        guard index + 3 <= bytes.count else { return Int.max / 2 }
        return Int(bytes[index]) << 16 | Int(bytes[index + 1]) << 8 | Int(bytes[index + 2])
    }
}

// MARK: - VBA-M

/// The cartridge's save inside a VBA-M Game Boy Advance state (decompressed), found by its neighbours rather than by a
/// fixed position, since the fields before it differ between VBA-M versions: the EEPROM's size (512 or 8192), 8 KB of
/// EEPROM data, the flash chip's two state words, its size (64 KB or 128 KB) and bank, then 128 KB of flash memory.
/// Measured on states the other app made in 2022 and 2026 (state version 10): the EEPROM data starts at byte 586,252.
enum VBAMState {
    static let eepromBytes = 0x2000
    static let flashBytes = 0x20000
    /// Where the EEPROM data starts in the states measured; other versions are looked for around it.
    static let knownEEPROMStart = 586_252
    private static let searchWindow = 16_384

    /// The save as VBA-M's own save file would hold it: the EEPROM's bytes, or the cartridge RAM or flash memory (32 KB,
    /// 64 KB or 128 KB). Empty when the game was never saved. Nil when the state isn't laid out as expected.
    static func inGameSave(_ state: Data) -> Data? {
        let bytes = [UInt8](state)
        guard let start = eepromStart(in: bytes) else { return nil }
        let eepromSize = word(bytes, start - 4)
        let flashStart = start + eepromBytes + 16
        let eeprom = bytes[start..<(start + eepromBytes)]
        let flash = bytes[flashStart..<(flashStart + flashBytes)]
        let eepromUsed = eeprom.contains { $0 != 0xFF } && eeprom.contains { $0 != 0 }
        let flashUsed = flash.contains { $0 != 0xFF } && flash.contains { $0 != 0 }
        switch (eepromUsed, flashUsed) {
        case (false, false): return Data()
        // A cartridge has one or the other; both in use means this isn't the layout Texel knows.
        case (true, true): return nil
        case (true, false):
            let beyond = eeprom.dropFirst(eepromSize).contains { $0 != 0xFF }
            return Data(eeprom.prefix(beyond ? eepromBytes : eepromSize))
        case (false, true):
            let used = (flash.lastIndex { $0 != 0xFF } ?? flashStart) - flashStart + 1
            return Data(flash.prefix(used <= 0x8000 ? 0x8000 : used <= 0x10000 ? 0x10000 : flashBytes))
        }
    }

    private static func eepromStart(in bytes: [UInt8]) -> Int? {
        if fits(bytes, knownEEPROMStart) { return knownEEPROMStart }
        let from = max(knownEEPROMStart - searchWindow, 8)
        return (from...(knownEEPROMStart + searchWindow)).first { fits(bytes, $0) }
    }

    /// The words around an EEPROM that starts at `start` are the ones VBA-M writes there.
    private static func fits(_ bytes: [UInt8], _ start: Int) -> Bool {
        let flash = start + eepromBytes
        guard start >= 4, flash + 16 + flashBytes <= bytes.count else { return false }
        return [0x200, 0x2000].contains(word(bytes, start - 4))
            && word(bytes, flash) < 16 && word(bytes, flash + 4) < 16
            && [0x10000, 0x20000].contains(word(bytes, flash + 8)) && word(bytes, flash + 12) < 2
    }

    private static func word(_ bytes: [UInt8], _ at: Int) -> Int {
        Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
    }
}

// MARK: - Snes9x

/// The cartridge RAM inside a Snes9x state (decompressed): the `SRA` block.
enum Snes9xState {
    /// Snes9x keeps 128 KB whatever the cartridge has, filled with this byte where the game never wrote.
    static let fill: UInt8 = 0x60

    /// The whole block, or empty when the game was never saved. Nil when the state has no such block.
    static func cartridgeRAM(_ state: Data) -> Data? {
        let bytes = [UInt8](state)
        guard let newline = bytes.prefix(32).firstIndex(of: 0x0A) else { return nil }
        var at = newline + 1
        // "SRA:131072:" then the data; a block of a million bytes or more has dashes and a 4-byte big-endian length.
        while at + 11 <= bytes.count {
            guard bytes[at + 3] == 0x3A, bytes[at + 10] == 0x3A else { return nil }
            let name = String(decoding: bytes[at..<(at + 3)], as: UTF8.self)
            let digits = bytes[(at + 4)..<(at + 10)]
            var length = 0
            var start = at + 11
            if digits.allSatisfy({ $0 == 0x2D }) {
                guard start + 4 <= bytes.count else { return nil }
                length = Int(bytes[start]) << 24 | Int(bytes[start + 1]) << 16 | Int(bytes[start + 2]) << 8 | Int(bytes[start + 3])
                start += 4
            } else {
                guard digits.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
                length = digits.reduce(0) { $0 * 10 + Int($1 - 0x30) }
            }
            guard start + length <= bytes.count else { return nil }
            if name == "SRA" {
                let ram = bytes[start..<(start + length)]
                return ram.allSatisfy { $0 == fill } || ram.allSatisfy { $0 == 0xFF } || ram.allSatisfy { $0 == 0 } ? Data() : Data(ram)
            }
            at = start + length
        }
        return nil
    }
}

/// How much save memory a Super Nintendo cartridge has, read from the ROM's own header.
enum SNESCartridgeSave {
    /// Enough of the ROM to hold either header position, with or without a 512-byte copier header.
    static let headerBytes = 0x10200

    /// The size in bytes, nil when no header is found or it names none (some games with an extra chip keep it
    /// elsewhere).
    static func size(romHeader: Data) -> Int? {
        let bytes = [UInt8](romHeader)
        for base in [0x7FC0, 0xFFC0, 0x7FC0 + 512, 0xFFC0 + 512] where base + 0x20 <= bytes.count {
            let complement = Int(bytes[base + 0x1C]) | Int(bytes[base + 0x1D]) << 8
            let checksum = Int(bytes[base + 0x1E]) | Int(bytes[base + 0x1F]) << 8
            guard complement ^ checksum == 0xFFFF, bytes[base..<(base + 21)].allSatisfy({ (0x20...0x7E).contains($0) }) else { continue }
            let exponent = Int(bytes[base + 0x18])
            return (1...7).contains(exponent) ? 1024 << exponent : nil
        }
        return nil
    }

    /// The cartridge RAM from a Snes9x state, cut to the cartridge's size when the ROM says it. Left whole otherwise:
    /// Texel's engine reads only as much as the cartridge has.
    static func fit(_ ram: Data, romHeader: Data?) -> Data {
        guard let size = romHeader.flatMap(size(romHeader:)), size < ram.count else { return ram }
        return Data(ram.prefix(size))
    }
}

// MARK: - Game Boy cartridge save size

/// How big Texel's engine (mGBA 0.10.5, src/gb/mbc.c) makes a Game Boy game's save memory, read from the ROM header.
enum GameBoyCartridgeSave: Equatable {
    case bytes(Int)
    /// The cartridge has no save memory.
    case none
    /// A cartridge whose save Texel's engine keeps in a different layout (MBC2, MBC6, MBC7, TAMA5).
    case otherLayout

    init?(romHeader: Data) {
        let header = [UInt8](romHeader.prefix(0x150))
        guard header.count >= 0x150 else { return nil }
        let type = header[0x147]
        if [0x05, 0x06, 0x20, 0x22, 0xFD].contains(type) { self = .otherLayout; return }
        switch header[0x149] {
        case 0: self = .none
        case 3: self = .bytes(0x8000)
        case 4: self = .bytes(0x20000)
        case 5: self = .bytes(0x10000)
        default: self = .bytes(0x2000)
        }
    }

    /// The cartridge RAM from a Gambatte state, cut to what Texel's engine keeps, or nil if it doesn't fit this game.
    /// Gambatte keeps whole 8 KB banks, the same sizes as Texel's engine, except that some versions keep 16 banks for
    /// header size 5 (64 KB); the game only uses the first 8 of them.
    func fit(_ sram: Data) -> Data? {
        guard case .bytes(let size) = self else { return nil }
        if sram.count == size { return Data(sram) }
        if size == 0x10000, sram.count == 0x20000 { return Data(sram.prefix(size)) }
        return nil
    }
}

// MARK: - What to do with a state for one game

enum OtherEmulatorStateImport {
    enum Plan: Equatable {
        /// Write these bytes as the game's in-game (battery) save, replacing the current one.
        case replaceInGameSave(Data)
        /// Add the state as a new save slot.
        case newSlot(Data)
        /// Nothing can be done for this game; the message says why.
        case refuse(String)
    }

    /// What Texel does with `state` for `game`, whose ROM file starts with `romHeader` (nil when it can't be read).
    static func plan(_ state: OtherEmulatorState, for game: Game, romHeader: Data?) -> Plan {
        guard state.engine.systems.contains(game.system) else {
            return .refuse(String(format: "This save state is for %@ games.".localized, systemNames(state.engine)))
        }
        switch state.content {
        case .damaged:
            return .refuse("This save state is damaged or incomplete. Export it again from the other app.".localized)
        case .otherVersion:
            return .refuse(String(format: "This state comes from a version of %@ that Texel’s engine can’t read.".localized, state.engine.name))
        case .otherLayout:
            return .refuse(String(format: "This state comes from a different build of %@ that lays its states out differently, so Texel’s engine can’t load it.".localized, state.engine.name))
        case .nothingToTake:
            return .refuse(String(format: "Texel plays %@ games with a different engine, and this kind of state keeps no separate copy of the game’s own save. In the other app, export the game’s save file (.sav or .srm) and import it here under In-game save.".localized, systemNames(state.engine)))
        case .state(let data):
            guard LibretroCore.Kind.forSystem(game.system) == state.engine.texelCore else {
                return .refuse("Texel’s engine for this console can’t open this save state.".localized)
            }
            return .newSlot(data)
        case .inGameSave(let sram):
            guard sram.contains(where: { $0 != 0xFF }), sram.contains(where: { $0 != 0 }) else {
                return .refuse("The game’s own save inside this state is empty: the game was never saved in it.".localized)
            }
            // Game Boy Advance and Super Nintendo saves go in as the other engine kept them (cut to the cartridge's size
            // when the ROM says it); Game Boy ones are fitted to the cartridge below.
            if state.engine == .vbam { return .replaceInGameSave(sram) }
            if state.engine == .snes9x { return .replaceInGameSave(SNESCartridgeSave.fit(sram, romHeader: romHeader)) }
            guard [.gb, .gbc].contains(game.system) else {
                return .refuse(String(format: "This save state is for %@ games.".localized, systemNames(state.engine)))
            }
            // Without a readable header the save goes in as it is, like Save files › Import from Files.
            guard let romHeader else { return .replaceInGameSave(sram) }
            guard let cartridge = GameBoyCartridgeSave(romHeader: romHeader) else { return .replaceInGameSave(sram) }
            switch cartridge {
            case .none:
                return .refuse(String(format: "“%@” has no in-game save memory, so this save can’t be from it. Check that you picked the right game.".localized, game.displayTitle))
            case .otherLayout:
                return .refuse(String(format: "Texel can’t move this save into “%@”: its cartridge keeps saves in a layout Texel doesn’t convert yet.".localized, game.displayTitle))
            case .bytes:
                guard let fitted = cartridge.fit(sram) else {
                    return .refuse(String(format: "This save doesn’t fit “%@”: it is a different size from the game’s save memory. Check that you picked the right game.".localized, game.displayTitle))
                }
                return .replaceInGameSave(fitted)
            }
        }
    }

    static func systemNames(_ engine: OtherEmulatorState.Engine) -> String {
        ListFormatter.localizedString(byJoining: engine.systems.map(\.name))
    }

    /// Reads the start of the game's ROM, for `plan`: enough for a Game Boy header (0x150 bytes) and for a Super
    /// Nintendo one, which sits near 32 KB or 64 KB in.
    static func romHeader(of file: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: SNESCartridgeSave.headerBytes)
    }

    /// Writes the in-game save where Texel keeps it, the same file Save files › Import from Files replaces.
    static func replaceInGameSave(_ save: Data, gameID: UUID) throws {
        try save.write(to: SaveStateStore.batterySaveURL(for: gameID), options: .atomic)
    }

    /// The game's slot that already holds exactly this state, so importing the same file again adds nothing.
    static func slot(holding state: Data, gameID: UUID) -> Int? {
        for slot in SaveStateStore.slots(for: gameID) {
            if let size = try? slot.stateURL.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > state.count + 64 { continue }
            if SaveStateStore.read(slot) == state { return slot.index }
        }
        return nil
    }

    /// Adds the state as the game's next manual slot and returns its number.
    @discardableResult
    static func addSlot(_ state: Data, gameID: UUID) throws -> Int {
        let next = (SaveStateStore.slots(for: gameID).map(\.index).max() ?? 0) + 1
        guard SaveStateStore.write(state, thumbnail: nil, gameID: gameID, index: next) != nil else {
            throw CocoaError(.fileWriteUnknown)
        }
        return next
    }
}

/// A save-state file handed to Texel (shared, opened from Files or picked in a Files picker), read into memory while
/// Texel still has access to it.
struct PendingSaveState: Identifiable, Equatable {
    let id = UUID()
    let fileName: String
    let data: Data
    /// The game whose page was open, chosen first if it is from the right console.
    var preferredGameID: UUID?

    /// Reads the file if it is a save state to show in `OtherEmulatorStateSheet`: named `.svs`, or starting like a
    /// state Texel recognizes. Files named like Texel's own saves (.state, .sav, .srm) take their usual routes.
    static func loadIfSaveState(_ url: URL, preferredGameID: UUID? = nil) -> PendingSaveState? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        guard ext == "svs" || (!["state", "sav", "srm"].contains(ext) && OtherEmulatorState.isCandidate(url)) else { return nil }
        return try? load(url, preferredGameID: preferredGameID)
    }

    /// Reads a picked or opened file. Security-scoped access is started and stopped here.
    static func load(_ url: URL, preferredGameID: UUID? = nil) throws -> PendingSaveState {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        var data = Data()
        var coordinationError: NSError?
        var readError: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { file in
            do {
                let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0, size <= OtherEmulatorState.maximumSize else { throw CocoaError(.fileReadTooLarge) }
                data = try Data(contentsOf: file)
            } catch { readError = error }
        }
        if let error = coordinationError ?? readError { throw error }
        return PendingSaveState(fileName: url.lastPathComponent, data: data, preferredGameID: preferredGameID)
    }
}
