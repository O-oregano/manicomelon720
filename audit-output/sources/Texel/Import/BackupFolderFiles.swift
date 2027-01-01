import Foundation
import os

/// The files of a backup folder the player picked, which is often in iCloud Drive or another cloud app's folder, where
/// most files may not be on the device yet. On an iPhone 18 Pro (iOS 27, Dec 2026) a 353-file iCloud Drive folder
/// showed only "The file “Game-…-game” couldn’t be opened." and nothing was read: one throwing call ended the whole
/// scan. So here nothing about one file can stop the folder: names are listed without reading any file, iCloud is asked
/// for the files that are still in the cloud (and waited for, with progress), and every read goes through a file
/// coordinator, which makes the provider put the file on the device first.
enum BackupFolderFiles {
    struct Item: Equatable {
        /// The file's own name. For an old-style iCloud placeholder (`.Name.icloud`), the name of the file it stands for.
        let name: String
        /// The file, or its placeholder.
        let url: URL
        /// The folder only holds an iCloud placeholder for this file: it isn't on the device.
        let isPlaceholder: Bool

        /// Where the file itself is (or will be once downloaded).
        var fileURL: URL { isPlaceholder ? url.deletingLastPathComponent().appendingPathComponent(name) : url }
    }

    /// The name of the file an old-style iCloud placeholder (`.Name.icloud`) stands for, or nil for any other name.
    static func placeholderName(_ fileName: String) -> String? {
        guard fileName.hasPrefix("."), fileName.hasSuffix(".icloud") else { return nil }
        let name = String(fileName.dropFirst().dropLast(".icloud".count))
        return name.isEmpty || name.hasPrefix(".") ? nil : name
    }

    /// The folder's files by name, without reading or prefetching anything about them (a file still in the cloud can
    /// fail that). Hidden files are left out; iCloud placeholders are listed under the name of their file.
    static func list(_ folder: URL) throws -> [Item] {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: folder.path, isDirectory: &isDirectory), !isDirectory.boolValue { throw BackupFolderError.notAFolder }
        let names: [String]
        do {
            names = try fm.contentsOfDirectory(atPath: folder.path)
        } catch {
            // Listing a file as a folder gives "The file “…” couldn’t be opened." (ENOTDIR), which says nothing useful.
            if ((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError)?.code == Int(ENOTDIR) { throw BackupFolderError.notAFolder }
            throw error
        }
        var items: [String: Item] = [:]
        for name in names {
            if let real = placeholderName(name) {
                if items[real] == nil { items[real] = Item(name: real, url: folder.appendingPathComponent(name), isPlaceholder: true) }
            } else if !name.hasPrefix(".") {
                // The file itself wins over a placeholder left beside it.
                items[name] = Item(name: name, url: folder.appendingPathComponent(name), isPlaceholder: false)
            }
        }
        return items.values.sorted { $0.name < $1.name }
    }

    /// The file's size, also while it is still in the cloud: a dataless file reports it, and an old-style placeholder
    /// keeps it in its property list.
    static func size(of item: Item) -> Int? {
        guard item.isPlaceholder else { return (try? item.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize }
        guard let data = try? Data(contentsOf: item.url),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return (info["NSURLFileSizeKey"] as? NSNumber)?.intValue
    }

    /// Files the player picked one by one, as listing items (an iCloud placeholder stands for its file), and the
    /// folders among them.
    static func items(picked urls: [URL]) -> (items: [Item], folders: [URL]) {
        var items: [Item] = []
        var folders: [URL] = []
        let fm = FileManager.default
        for url in urls {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { folders.append(url); continue }
            if let real = placeholderName(url.lastPathComponent) {
                let file = url.deletingLastPathComponent().appendingPathComponent(real)
                // Once downloaded, the file sits where its placeholder was.
                if fm.fileExists(atPath: file.path) { items.append(Item(name: real, url: file, isPlaceholder: false)) }
                else { items.append(Item(name: real, url: url, isPlaceholder: true)) }
            } else {
                items.append(Item(name: url.lastPathComponent, url: url, isPlaceholder: false))
            }
        }
        return (items, folders)
    }

    // MARK: Reading through a file coordinator

    /// Runs `body` on the file through a file coordinator, so iCloud Drive or another cloud app puts the file on the
    /// device first. Nil if the file can't be read. Never call it on the main thread.
    static func reading<T>(_ url: URL, _ body: (URL) throws -> T?) -> T? {
        var result: T?
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { actual in
            result = try? body(actual)
        }
        return result
    }

    /// The file's bytes, read through a file coordinator.
    static func data(_ url: URL) -> Data? {
        reading(url) { try Data(contentsOf: $0, options: .mappedIfSafe) }
    }

    /// Copies the file, read through a file coordinator.
    static func copy(_ url: URL, to destination: URL) -> Bool {
        reading(url) { source -> Bool in
            try FileManager.default.copyItem(at: source, to: destination)
            return true
        } ?? false
    }

    // MARK: Downloading from iCloud Drive

    enum DownloadResult: Equatable {
        case done
        /// iCloud stopped delivering: this many files are still in the cloud.
        case stalled(Int)
        case cancelled
    }

    /// Asks iCloud for every file that isn't on the device and waits until each is, smallest first (the record files,
    /// then the games, saves and states). `progress` gets the files that arrived and the files asked for; it isn't
    /// called when everything is already on the device. Files iCloud refuses, or that report a download error, are
    /// left for the read, which then lists them as unreadable.
    ///
    /// The games come last and are the largest files: a 256 MB one can take many minutes during which no file arrives.
    /// So the wait before calling the download stalled grows with the size of the smallest file still on its way.
    static func download(_ items: [Item], with downloader: BackupDownloader, isCancelled: @Sendable () -> Bool,
                         progress: @Sendable (Int, Int) -> Void) async -> DownloadResult {
        let missing = items.filter { downloader.state($0) == .notDownloaded }
        guard !missing.isEmpty else { return .done }
        let sized = missing.map { ($0, size(of: $0) ?? .max) }
        let records = sized.filter { $0.1 <= OtherEmulatorBackup.largestRecord }.sorted { $0.1 < $1.1 }.map(\.0)
        let blobs = sized.filter { $0.1 > OtherEmulatorBackup.largestRecord }.sorted { $0.1 < $1.1 }.map(\.0)
        let sizes = Dictionary(sized.map { ($0.0.name, $0.1) }, uniquingKeysWith: { first, _ in first })
        let total = missing.count
        var arrived = 0
        progress(0, total)
        for group in [records, blobs] where !group.isEmpty {
            var waiting: [Item] = []
            for item in group {
                if isCancelled() { return .cancelled }
                if (try? downloader.request(item)) != nil { waiting.append(item) } else { arrived += 1 }
            }
            progress(arrived, total)
            var lastArrival = ContinuousClock.now
            var lastRequest = ContinuousClock.now
            while !waiting.isEmpty {
                if isCancelled() { return .cancelled }
                let before = waiting.count
                waiting.removeAll { downloader.state($0) != .notDownloaded }
                if waiting.count < before {
                    arrived += before - waiting.count
                    progress(arrived, total)
                    lastArrival = .now
                }
                if waiting.isEmpty { break }
                let next = waiting.compactMap { sizes[$0.name] }.filter { $0 != .max }.min() ?? 0
                if ContinuousClock.now - lastArrival > downloader.patience(forBytes: next) { return .stalled(total - arrived) }
                // Asking again is harmless, and helps when iCloud dropped a request.
                if ContinuousClock.now - lastRequest > downloader.repeatRequestAfter {
                    for item in waiting { try? downloader.request(item) }
                    lastRequest = .now
                }
                try? await Task.sleep(for: downloader.pollInterval)
            }
        }
        return .done
    }
}

/// How the import asks for files that aren't on the device and learns when they are. `iCloud` is the real one; tests
/// and the simulator use stand-ins, since the simulator has no iCloud Drive to download from.
struct BackupDownloader: @unchecked Sendable {
    enum State: Equatable {
        /// On the device (or not a cloud file at all).
        case local
        case notDownloaded
        /// iCloud reports an error for it; the read will list it as unreadable.
        case failed
    }

    /// The file's state now, read fresh each time.
    var state: (BackupFolderFiles.Item) -> State
    /// Asks for the file.
    var request: (BackupFolderFiles.Item) throws -> Void
    var pollInterval: Duration = .milliseconds(500)
    /// How long without any file arriving before giving up, when the next file is small.
    var stallTimeout: Duration = .seconds(180)
    var repeatRequestAfter: Duration = .seconds(30)
    /// The slowest connection still worth waiting for, in bytes a second.
    var slowestConnection: Double = 250_000
    /// The longest wait for one file, however large.
    var longestWait: Duration = .seconds(1800)

    /// How long to wait for a file of this size before calling the download stalled.
    func patience(forBytes bytes: Int) -> Duration {
        min(stallTimeout + .seconds(Double(bytes) / slowestConnection), max(longestWait, stallTimeout))
    }

    static let iCloud = BackupDownloader(state: iCloudState, request: { item in
        do {
            try FileManager.default.startDownloadingUbiquitousItem(at: item.fileURL)
        } catch where item.isPlaceholder {
            try FileManager.default.startDownloadingUbiquitousItem(at: item.url)
        }
    })

    private static func iCloudState(_ item: BackupFolderFiles.Item) -> State {
        let fm = FileManager.default
        if item.isPlaceholder, !fm.fileExists(atPath: item.fileURL.path) {
            return fm.fileExists(atPath: item.url.path) ? .notDownloaded : .failed
        }
        // A new URL each time: a URL caches the resource values it read.
        let url = URL(fileURLWithPath: item.fileURL.path)
        guard let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
                                                             .ubiquitousItemDownloadingErrorKey]),
              values.isUbiquitousItem == true else { return .local }
        if values.ubiquitousItemDownloadingError != nil { return .failed }
        return values.ubiquitousItemDownloadingStatus == .current ? .local : .notDownloaded
    }

    #if DEBUG
    /// For the simulator (`-fakeBackupDownload <seconds per file>`): every file acts as if it were still in iCloud Drive,
    /// and they arrive one at a time, in the order they were asked for.
    static func simulated(secondsPerFile: Double) -> BackupDownloader {
        let asked = OSAllocatedUnfairLock(initialState: (start: ContinuousClock.Instant?.none, order: [String: Int]()))
        return BackupDownloader(state: { item in
            asked.withLock { asked in
                guard let start = asked.start, let index = asked.order[item.name] else { return .notDownloaded }
                return ContinuousClock.now - start >= .seconds(secondsPerFile * Double(index + 1)) ? .local : .notDownloaded
            }
        }, request: { item in
            asked.withLock { asked in
                if asked.start == nil { asked.start = .now }
                if asked.order[item.name] == nil { asked.order[item.name] = asked.order.count }
            }
        }, pollInterval: .milliseconds(200))
    }
    #endif
}

/// A stop request that work running in detached tasks can see (they don't inherit the cancellation of the task that
/// started them).
final class BackupCancelFlag: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: false)
    var isSet: Bool { lock.withLock { $0 } }
    func set() { lock.withLock { $0 = true } }
}

enum BackupFolderError: LocalizedError {
    case notABackup
    /// The picker handed over a file rather than a folder.
    case notAFolder
    /// iCloud Drive stopped delivering files; this many are still in the cloud.
    case stalled(Int)

    var errorDescription: String? {
        switch self {
        case .notABackup:
            "This folder isn’t a backup from another emulator. Pick the folder that holds its Game, GameSave and SaveState files.".localized
        case .notAFolder:
            "Pick the folder itself, not a file inside it.".localized
        case .stalled:
            "Some files are still in iCloud Drive. Keep Texel open, or download the folder in Files, then try again.".localized
        }
    }
}
