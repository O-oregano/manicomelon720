import Foundation

/// A persistent reference to a user-selected folder outside Texel's sandbox.
/// The folder's contents are never copied, moved, renamed, or deleted.
struct TexelLinkedFolder: Codable, Identifiable, Sendable {
    let id: UUID
    let displayName: String
    let bookmarkData: Data
    let addedAt: Date

    init(id: UUID = UUID(), displayName: String, bookmarkData: Data, addedAt: Date = .now) {
        self.id = id
        self.displayName = displayName
        self.bookmarkData = bookmarkData
        self.addedAt = addedAt
    }
}

struct TexelLinkedGameCandidate: Sendable {
    enum Kind: String, Sendable {
        case xbox360ISO
        case xbox360ZAR
        case xbox360Extracted
        case xboxOriginalExtracted
    }

    let url: URL
    let displayName: String
    let kind: Kind
}

/// Stores security-scoped folder bookmarks and discovers game files in place.
/// LibraryStore registration is intentionally left to the Texel-facing layer:
/// scanning a linked folder must not silently import or duplicate its files.
final class TexelLinkedFolderStore: @unchecked Sendable {
    enum LinkError: LocalizedError {
        case notDirectory
        case accessDenied(String)
        case staleBookmark(String)
        case unreadableFolder(String)

        var errorDescription: String? {
            switch self {
            case .notDirectory:
                return "The selected location is not a folder."
            case .accessDenied(let name):
                return "Texel could not access the linked folder: \(name)"
            case .staleBookmark(let name):
                return "The saved folder permission is no longer valid: \(name). Link the folder again."
            case .unreadableFolder(let name):
                return "Texel could not scan the linked folder: \(name)"
            }
        }
    }

    private let defaults: UserDefaults
    private let storageKey: String
    private let lock = NSLock()

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = "Texel.LinkedFolders.v1"
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    func folders() -> [TexelLinkedFolder] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: storageKey),
              let records = try? JSONDecoder().decode([TexelLinkedFolder].self, from: data) else {
            return []
        }
        return records
    }

    @discardableResult
    func linkFolder(_ folderURL: URL) throws -> TexelLinkedFolder {
        let didStartAccess = folderURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccess {
                folderURL.stopAccessingSecurityScopedResource()
            }
        }

        let values: URLResourceValues
        do {
            values = try folderURL.resourceValues(forKeys: [.isDirectoryKey])
        } catch {
            throw LinkError.accessDenied(folderURL.lastPathComponent)
        }
        guard values.isDirectory == true else {
            throw LinkError.notDirectory
        }

        let bookmark: Data
        do {
            bookmark = try folderURL.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            throw LinkError.accessDenied(folderURL.lastPathComponent)
        }

        let record = TexelLinkedFolder(
            displayName: folderURL.lastPathComponent,
            bookmarkData: bookmark
        )

        lock.lock()
        defer { lock.unlock() }
        var current = decodeRecords()
        current.removeAll { $0.id == record.id }
        current.append(record)
        try encodeRecords(current)
        return record
    }

    func unlinkFolder(id: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        var current = decodeRecords()
        current.removeAll { $0.id == id }
        try encodeRecords(current)
    }

    /// Resolves the bookmark and refreshes it if the system reports it stale.
    /// Callers must keep the returned URL's security scope open while using it.
    func resolve(_ record: TexelLinkedFolder) throws -> URL {
        var isStale = false
        let url: URL
        do {
            url = try URL(
                resolvingBookmarkData: record.bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
        } catch {
            throw LinkError.staleBookmark(record.displayName)
        }

        guard isStale else { return url }
        let didStartAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let refreshed: Data
        do {
            refreshed = try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            throw LinkError.staleBookmark(record.displayName)
        }

        let replacement = TexelLinkedFolder(
            id: record.id,
            displayName: url.lastPathComponent,
            bookmarkData: refreshed,
            addedAt: record.addedAt
        )
        lock.lock()
        defer { lock.unlock() }
        var current = decodeRecords()
        if let index = current.firstIndex(where: { $0.id == record.id }) {
            current[index] = replacement
            try encodeRecords(current)
        }
        return url
    }

    /// Scans a linked folder without copying its contents. Only known XeniOS
    /// launch formats are returned; content packages are not misidentified as games.
    func scan(_ record: TexelLinkedFolder) throws -> [TexelLinkedGameCandidate] {
        let folderURL = try resolve(record)
        // XeFu system files are dependencies, not library games.
        if folderURL.lastPathComponent.lowercased() == "compatibility" {
            return []
        }
        let didStartAccess = folderURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccess {
                folderURL.stopAccessingSecurityScopedResource()
            }
        }

        guard didStartAccess else {
            throw LinkError.accessDenied(record.displayName)
        }
        let enumerator = FileManager.default.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isHiddenKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )
        guard let enumerator else {
            throw LinkError.unreadableFolder(record.displayName)
        }

        var candidates: [TexelLinkedGameCandidate] = []
        var seen = Set<String>()

        for case let url as URL in enumerator {
            if url.lastPathComponent.lowercased() == "compatibility" {
                enumerator.skipDescendants()
                continue
            }
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: [.isRegularFileKey, .isHiddenKey])
            } catch {
                continue
            }
            guard values.isRegularFile == true, values.isHidden != true else { continue }

            let ext = url.pathExtension.lowercased()
            let candidate: TexelLinkedGameCandidate?
            switch ext {
            case "iso":
                candidate = TexelLinkedGameCandidate(
                    url: url, displayName: url.deletingPathExtension().lastPathComponent,
                    kind: .xbox360ISO
                )
            case "zar":
                candidate = TexelLinkedGameCandidate(
                    url: url, displayName: url.deletingPathExtension().lastPathComponent,
                    kind: .xbox360ZAR
                )
            case "xex":
                let lowerName = url.lastPathComponent.lowercased()
                guard lowerName != "xbox.xex",
                      !lowerName.hasPrefix("xefu"),
                      !lowerName.hasPrefix("config_loader") else { continue }
                candidate = TexelLinkedGameCandidate(
                    url: url, displayName: url.deletingPathExtension().lastPathComponent,
                    kind: .xbox360Extracted
                )
            case "xbe":
                candidate = TexelLinkedGameCandidate(
                    url: url, displayName: url.deletingPathExtension().lastPathComponent,
                    kind: .xboxOriginalExtracted
                )
            default:
                candidate = nil
            }

            guard let candidate else { continue }
            let key = url.standardizedFileURL.path
            guard seen.insert(key).inserted else { continue }
            candidates.append(candidate)
        }

        return candidates.sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }

    private func decodeRecords() -> [TexelLinkedFolder] {
        guard let data = defaults.data(forKey: storageKey),
              let records = try? JSONDecoder().decode([TexelLinkedFolder].self, from: data) else {
            return []
        }
        return records
    }

    private func encodeRecords(_ records: [TexelLinkedFolder]) throws {
        let data = try JSONEncoder().encode(records)
        defaults.set(data, forKey: storageKey)
    }
}
