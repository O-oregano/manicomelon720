import SwiftUI
import UniformTypeIdentifiers

/// A cheat currently loaded in the Switch engine's `TamperMachine`.
struct SwitchLoadedCheat: Identifiable, Equatable {
    var id: String { key }
    let key: String
    let name: String
    var enabled: Bool
}

/// Atmosphere cheat file parsing, build-ID validation, and storage for Switch games (Texel+ only).
enum SwitchCheats {
    struct Entry: Equatable {
        let name: String
        let instructions: [String]
        let isMaster: Bool
    }

    struct ParsedFile: Equatable {
        let entries: [Entry]
        let masterCodes: [Entry]
        let declaredBuildIDs: [String]
    }

    enum BuildCheckResult: Equatable {
        case matches
        case unspecified
        case wrongBuild(found: [String], expected: [String])
    }

    /// Strips MeloNX's `<Name Cheat>` wrapper when displaying a cheat name in the UI.
    static func cleanDisplayName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<") && trimmed.hasSuffix(" Cheat>") {
            return String(trimmed.dropFirst(1).dropLast(" Cheat>".count))
        }
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
            return String(trimmed.dropFirst(1).dropLast(1))
        }
        return trimmed
    }

    /// Parses an Atmosphere / EdiZon `.txt` cheat file:
    /// - `[Cheat name]` starts a toggleable cheat block
    /// - `{Master code}` starts a master-code block
    /// - Valid instruction lines contain 1–3 space-separated 8-hex-digit words
    /// - Comments (`//`, `#`, `;`) and malformed lines are ignored
    /// - Any `Build ID:` / `BID:` header lines are extracted as 16-char uppercase hex IDs
    static func parse(_ text: String) -> ParsedFile {
        var entries: [Entry] = []
        var masterCodes: [Entry] = []
        var declaredBuildIDs: [String] = []
        var currentName: String?
        var currentIsMaster = false
        var currentInstructions: [String] = []

        func flush() {
            guard let name = currentName, !currentInstructions.isEmpty else {
                currentName = nil
                currentInstructions = []
                return
            }
            let item = Entry(name: name, instructions: currentInstructions, isMaster: currentIsMaster)
            if currentIsMaster {
                masterCodes.append(item)
            } else {
                entries.append(item)
            }
            currentName = nil
            currentInstructions = []
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            // Check for Build ID / BID metadata anywhere (even in comments)
            if let bid = extractBuildID(fromHeaderLine: line), !declaredBuildIDs.contains(bid) {
                declaredBuildIDs.append(bid)
                continue
            }

            if line.hasPrefix("//") || line.hasPrefix("#") || line.hasPrefix(";") {
                continue
            }

            if line.hasPrefix("[") && line.hasSuffix("]") && line.count > 2 {
                flush()
                currentName = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                currentIsMaster = false
                continue
            }

            if line.hasPrefix("{") && line.hasSuffix("}") && line.count > 2 {
                flush()
                currentName = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                currentIsMaster = true
                continue
            }

            if currentName != nil, let instruction = canonicalInstruction(line) {
                currentInstructions.append(instruction)
            }
        }
        flush()

        return ParsedFile(entries: entries, masterCodes: masterCodes, declaredBuildIDs: declaredBuildIDs)
    }

    /// Validates an Atmosphere instruction line (1 to 3 whitespace-separated 8-hex-digit words).
    static func canonicalInstruction(_ line: String) -> String? {
        // Strip trailing inline comments
        var clean = line
        for marker in ["//", "#", ";"] {
            if let range = clean.range(of: marker) {
                clean = String(clean[..<range.lowerBound])
            }
        }
        let words = clean.split(whereSeparator: \.isWhitespace).map { String($0).uppercased() }
        guard (1...3).contains(words.count) else { return nil }
        guard words.allSatisfy({ $0.utf8.count == 8 && $0.utf8.allSatisfy(isHexASCII) }) else { return nil }
        return words.joined(separator: " ")
    }

    /// Extracts a 16-hex-char Build ID from a header line like `Build ID: 155c8506c654fb4d` or `[... TID=0100... BID=1D71738C36145136]`.
    static func extractBuildID(fromHeaderLine line: String) -> String? {
        let lower = line.lowercased()
        let markers = ["build id", "buildid", "bid"]
        guard let markerRange = markers.compactMap({ lower.range(of: $0) }).first else { return nil }
        let suffix = line[markerRange.upperBound...]
        let tokens = suffix.split { !$0.isHexDigit }.map { String($0).uppercased() }
        return tokens.first { $0.utf8.count == 16 || $0.utf8.count == 32 }
            .map { String($0.prefix(16)) }
    }

    /// Extracts a 16-hex-char Build ID from a filename like `D1CEB177087BE472.txt`.
    static func extractBuildID(fromFileName name: String?) -> String? {
        guard let name else { return nil }
        let stem = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard stem.utf8.count == 16 && stem.utf8.allSatisfy(isHexASCII) else { return nil }
        return stem
    }

    /// Compares any Build ID declared in the filename or file text against the running game's Build IDs.
    static func checkBuildID(fileName: String?, text: String, expectedBuildIDs: [String]) -> BuildCheckResult {
        let expected = expectedBuildIDs.map { String($0.prefix(16)).uppercased() }.filter { !$0.isEmpty }
        guard !expected.isEmpty else { return .unspecified }

        var found: [String] = []
        if let fromName = extractBuildID(fromFileName: fileName) {
            found.append(fromName)
        }
        for bid in parse(text).declaredBuildIDs where !found.contains(bid) {
            found.append(bid)
        }
        guard !found.isEmpty else { return .unspecified }
        if found.contains(where: { expected.contains($0) }) {
            return .matches
        }
        return .wrongBuild(found: found, expected: expected)
    }

    static func cheatsDirectory(for titleID: UInt64, dataDirectory: URL = SwitchCore.dataDirectory) -> URL {
        let baseID = String(format: "%016llx", titleID & ~0x1FFF)
        return dataDirectory.appending(path: "mods/contents/\(baseID)/cheats", directoryHint: .isDirectory)
    }

    @discardableResult
    static func installCheatFile(_ text: String, buildID: String, titleID: UInt64,
                                 dataDirectory: URL = SwitchCore.dataDirectory) throws -> URL {
        let dir = cheatsDirectory(for: titleID, dataDirectory: dataDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let normalizedBuild = String(buildID.prefix(16)).uppercased()
        let file = dir.appending(path: "\(normalizedBuild).txt")
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    private static func isHexASCII(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
    }
}

/// Pause menu › Cheats for Nintendo Switch games (Texel+ only).
struct SwitchCheatsSheet: View {
    let game: Game
    let rom: URL?

    @Environment(\.dismiss) private var dismiss
    @State private var cheats: [SwitchLoadedCheat] = []
    @State private var buildIDs: [String] = []
    @State private var importing = false
    @State private var errorMessage: String?

    private var titleID: UInt64? {
        rom.flatMap { SwitchPackage.titleID(of: $0) }
    }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
                if cheats.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("No cheat file for this game yet.")
                                .font(.headline)
                            Text("Import an Atmosphere cheat file (.txt) from Files to turn cheats on or off while playing.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                } else {
                    Section {
                        ForEach($cheats) { $cheat in
                            Toggle(cheat.name, isOn: $cheat.enabled)
                                .onChange(of: cheat.enabled) { _, _ in
                                    applyEnabledCheats()
                                }
                        }
                    } footer: {
                        Text("Changes apply right away and are remembered next time you play.")
                    }
                }
                Section {
                    Button {
                        importing = true
                    } label: {
                        Label("Import cheat file", systemImage: "square.and.arrow.down")
                    }
                } footer: {
                    if let primary = buildIDs.first {
                        Text(verbatim: String(format: "Game version ID: %@".localized, primary))
                    }
                }
            }
            .navigationTitle("Cheats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText]) { result in
                handleImport(result)
            }
            .onAppear(perform: refresh)
        }
    }

    private func refresh() {
        guard case .success(let core) = SwitchCore.shared else { return }
        buildIDs = core.activeBuildIDs()
        cheats = core.listLoadedCheats()
    }

    private func applyEnabledCheats() {
        guard case .success(let core) = SwitchCore.shared else { return }
        let enabledKeys = cheats.filter(\.enabled).map(\.key)
        core.setEnabledCheats(enabledKeys)
    }

    private func handleImport(_ result: Result<URL, Error>) {
        errorMessage = nil
        guard case .success(let url) = result else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }

        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            errorMessage = "Couldn't read this cheat file.".localized
            return
        }

        let parsed = SwitchCheats.parse(text)
        guard !parsed.entries.isEmpty || !parsed.masterCodes.isEmpty else {
            errorMessage = "No valid Atmosphere cheat codes were found in this file.".localized
            return
        }

        if case .wrongBuild = SwitchCheats.checkBuildID(fileName: url.lastPathComponent, text: text, expectedBuildIDs: buildIDs) {
            errorMessage = "These cheats are for a different version of the game.".localized
            return
        }

        guard let titleID, let targetBuildID = buildIDs.first else {
            errorMessage = "Start the game first so Texel can match the game version.".localized
            return
        }

        do {
            try SwitchCheats.installCheatFile(text, buildID: targetBuildID, titleID: titleID)
            if case .success(let core) = SwitchCore.shared {
                _ = core.reloadCheats()
            }
            refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
