import Foundation
import SWCompression
import ZIPFoundation

enum ArchiveKind: String {
    case zip, sevenZip, tar, gzip, xz, bzip2, rar

    /// Identifies an archive by its magic bytes, falling back to the extension.
    static func detect(_ url: URL) -> ArchiveKind? {
        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            let head = [UInt8]((try? handle.read(upToCount: 8)) ?? Data())
            if head.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return .zip }
            if head.starts(with: [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { return .sevenZip }
            if head.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07]) { return .rar }
            if head.starts(with: [0x1F, 0x8B]) { return .gzip }
            if head.starts(with: [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) { return .xz }
            if head.starts(with: [0x42, 0x5A, 0x68]) { return .bzip2 }
            if (try? handle.seek(toOffset: 257)) != nil,
               let magic = try? handle.read(upToCount: 5), String(decoding: magic, as: UTF8.self) == "ustar" {
                return .tar
            }
        }
        switch url.pathExtension.lowercased() {
        case "zip", "vpk": return .zip
        case "7z": return .sevenZip
        case "rar": return .rar
        case "tar": return .tar
        case "gz", "tgz": return .gzip
        case "xz", "txz": return .xz
        case "bz2", "tbz", "tbz2": return .bzip2
        default: return nil
        }
    }
}

enum ArchiveError: LocalizedError {
    case passwordRequired
    case failure(String)
    case empty
    /// Cut short, damaged, or not the kind of archive its name says.
    case damaged
    /// A compression method Texel can't decode, named by the archive reader ("PPMd").
    case unsupportedMethod(String)
    /// A web page saved under the archive's name: the download didn't finish.
    case webPage
    case noSpace(needed: Int64?)
    /// Stopped before the end (the system ended a background job, or the player stopped it).
    case stopped

    var errorDescription: String? {
        switch self {
        case .passwordRequired: "This archive needs a password.".localized
        case .failure(let message): message
        case .empty: "The archive has no files in it.".localized
        case .damaged:
            "This archive is incomplete or damaged. The download may have stopped early: download it again and add the new file.".localized
        case .unsupportedMethod(let method):
            String(format: "This archive is compressed with %@, which Texel can't open. Unpack it on a computer, or save it again as a regular .zip or .7z.".localized, method)
        case .webPage:
            "This file is a web page, not an archive. The site showed a page instead of starting the download: open the link again and wait for the real file.".localized
        case .noSpace(let needed?):
            String(format: "There isn't enough free space. Unpacking this needs about %@ more.".localized,
                   ByteCountFormatter.string(fromByteCount: needed, countStyle: .file))
        case .noSpace(nil):
            "There isn't enough free space to unpack this.".localized
        case .stopped:
            "Unpacking stopped before the end. Add it again to finish.".localized
        }
    }
}

/// Follows one or more extractions: how many bytes reached the disk so far, and a way to stop them between writes.
final class ArchiveJob: @unchecked Sendable {
    let id: Int64 = texel_archive_job_begin()
    private let lock = NSLock()
    private var cancelled = false
    var written: Int64 { texel_archive_job_written(id) }
    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() {
        lock.withLock { cancelled = true }
        texel_archive_job_cancel(id)
    }
    deinit { texel_archive_job_end(id) }
}

enum ArchiveExtractor {
    /// Unpacks `url` into `destination`. ZIP, 7z, and RAR stream to disk. The other formats are decoded in memory.
    /// `job` follows the unpacking from another thread (ZIP, 7z and RAR only): bytes written, and a way to stop it.
    static func extract(_ url: URL, kind: ArchiveKind, to destination: URL, password: String = "", job: ArchiveJob? = nil) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)

        switch kind {
        case .zip, .sevenZip, .rar:
            var message: UnsafeMutablePointer<CChar>?
            let result = texel_extract_archive_job(job?.id ?? 0, url.path, kind.rawValue, destination.path, password, &message)
            defer { free(message) }
            let detail = message.map { String(cString: $0) }
            switch result {
            case 0: break
            case 1: throw ArchiveError.passwordRequired
            case 3: throw ArchiveError.damaged
            case 4: throw ArchiveError.unsupportedMethod(detail ?? "?")
            case 5: throw ArchiveError.webPage
            case 6: throw ArchiveError.noSpace(needed: nil)
            case 7: throw ArchiveError.stopped
            default: throw ArchiveError.failure(detail ?? "Couldn’t read this archive.".localized)
            }

        case .tar:
            try untar(try Data(contentsOf: url, options: .mappedIfSafe), into: destination)

        case .gzip, .xz, .bzip2:
            let packed = try Data(contentsOf: url, options: .mappedIfSafe)
            let unpacked: Data
            switch kind {
            case .gzip: unpacked = try GzipArchive.unarchive(archive: packed)
            case .xz: unpacked = try XZArchive.unarchive(archive: packed)
            default: unpacked = try BZip2.decompress(data: packed)
            }
            if isTar(unpacked) {
                try untar(unpacked, into: destination)
            } else {
                // A single compressed file: "game.iso.gz" becomes "game.iso".
                try write(unpacked, named: url.deletingPathExtension().lastPathComponent, into: destination)
            }

        }
    }

    /// The total size of an archive's files as its directory lists them, or nil when it doesn't (RAR, tar).
    static func unpackedSize(_ url: URL, kind: ArchiveKind) -> Int64? {
        guard kind == .zip || kind == .sevenZip else { return nil }
        let size = texel_archive_unpacked_size(url.path, kind.rawValue)
        return size >= 0 ? size : nil
    }

    /// Extensions of archives a game commonly comes wrapped in. Archives inside archives are opened only when named
    /// like this, so a game's own data files that happen to be ZIPs stay as they are.
    static let nestedExtensions: Set<String> = ["zip", "7z", "rar", "tar", "gz", "tgz", "xz", "txz", "bz2", "tbz", "tbz2", "vpk"]

    /// Opens the archives inside an unpacked archive (a ZIP of ZIPs, a 7z holding a RAR), up to `levels` deep and at
    /// most `limit` of them. Each opens into a folder beside it named after it, and the inner archive is then deleted
    /// to free its space. Game folders (Vita, Wii U) are left alone. An inner archive that can't be read is left in
    /// place and reported; one that needs a password other than `password` throws `passwordRequired`.
    @discardableResult
    static func extractNested(in folder: URL, password: String, levels: Int = 3, limit: Int = 64) throws -> (opened: Int, problems: [String]) {
        let fm = FileManager.default
        var opened = 0
        var problems: [String] = []
        var failed = Set<URL>()
        for _ in 0..<levels {
            let inner = nestedArchives(in: folder).filter { !failed.contains($0) }
            if inner.isEmpty { break }
            for file in inner {
                guard opened < limit, let kind = ArchiveKind.detect(file) else { continue }
                let destination = uniqueFolder(named: file.deletingPathExtension().lastPathComponent, beside: file)
                do {
                    try extract(file, kind: kind, to: destination, password: password)
                    try? fm.removeItem(at: file)
                    opened += 1
                } catch ArchiveError.passwordRequired {
                    throw ArchiveError.passwordRequired
                } catch {
                    try? fm.removeItem(at: destination)
                    failed.insert(file)
                    problems.append("\(file.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }
        return (opened, problems)
    }

    /// Archive files under `folder`, not looking inside game folders.
    static func nestedArchives(in folder: URL) -> [URL] {
        let fm = FileManager.default
        if RomIdentifier.launchFile(inGameFolder: folder) != nil
            || fm.fileExists(atPath: folder.appendingPathComponent("sce_sys/param.sfo").path) { return [] }
        let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        var found: [URL] = []
        for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where !item.path.contains("__MACOSX") {
            if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                found += nestedArchives(in: item)
            } else if nestedExtensions.contains(item.pathExtension.lowercased()), !RomIdentifier.isRom(item) {
                found.append(item)
            }
        }
        return found
    }

    private static func uniqueFolder(named name: String, beside file: URL) -> URL {
        let parent = file.deletingLastPathComponent()
        let base = name.isEmpty ? "Archive" : name
        var candidate = parent.appendingPathComponent(base, isDirectory: true)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = parent.appendingPathComponent("\(base) \(number)", isDirectory: true)
            number += 1
        }
        return candidate
    }

    private static func isTar(_ data: Data) -> Bool {
        guard data.count > 262 else { return false }
        return String(decoding: data.subdata(in: 257..<262), as: UTF8.self) == "ustar"
    }

    private static func untar(_ data: Data, into destination: URL) throws {
        for entry in try TarContainer.open(container: data) where entry.info.type == .regular {
            guard let content = entry.data else { continue }
            try write(content, named: entry.info.name, into: destination)
        }
    }

    /// Writes one entry, dropping any path component that would escape the destination.
    private static func write(_ data: Data, named name: String, into destination: URL) throws {
        let parts = name.split(whereSeparator: { $0 == "/" || $0 == "\\" })
            .map(String.init)
            .filter { $0 != ".." && $0 != "." && !$0.isEmpty }
        guard !parts.isEmpty else { return }
        let target = parts.reduce(destination) { $0.appendingPathComponent($1) }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target)
    }
}
