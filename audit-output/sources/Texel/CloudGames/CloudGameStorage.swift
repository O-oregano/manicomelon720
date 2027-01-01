import Foundation

/// Reads a cloud game folder: lists its files and downloads one at a time. Never writes to or deletes from it.
protocol CloudGameStorage {
    func list() async throws -> [CloudRemoteFile]
    /// Downloads `file` to `destination`. `progress` gets the bytes received so far for this file.
    func download(_ file: CloudRemoteFile, to destination: URL, progress: @escaping @Sendable (Int64) -> Void) async throws
}

enum CloudGameStorages {
    static func make(_ source: CloudGameSource, session: URLSessionConfiguration = .default) throws -> CloudGameStorage {
        switch source.kind {
        case .folder:
            #if DEBUG
            // Simulator test hook: `-cloudGamesFolder /path/on/the/Mac` stands in for a folder chosen in Files.
            if source.bookmark == nil, let path = UserDefaults.standard.string(forKey: "cloudGamesFolder") {
                return FolderGameStorage(directory: URL(fileURLWithPath: path, isDirectory: true))
            }
            #endif
            guard let bookmark = source.bookmark else { throw SyncProblem("Texel can’t open this folder anymore. Add it again under Games in the cloud.") }
            return try FolderGameStorage(bookmark: bookmark)
        case .google: return DriveGameStorage(source, configuration: session)
        case .dropbox: return DropboxGameStorage(source, configuration: session)
        }
    }
}

// MARK: - Files (iCloud Drive, On My iPhone, providers that hand out folders)

final class FolderGameStorage: CloudGameStorage {
    private let root: URL
    private let scoped: Bool
    private let fm = FileManager.default

    init(bookmark: Data) throws {
        var stale = false
        root = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        scoped = root.startAccessingSecurityScopedResource()
        guard scoped else { throw SyncProblem("Texel can’t open this folder anymore. Add it again under Games in the cloud.") }
    }

    init(directory: URL) { root = directory; scoped = false }
    deinit { if scoped { root.stopAccessingSecurityScopedResource() } }

    func list() async throws -> [CloudRemoteFile] {
        var error: NSError?
        var result: Result<[CloudRemoteFile], Error> = .success([])
        let base = root.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: root, options: .withoutChanges, error: &error) { url in
            result = Result {
                let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .totalFileSizeKey, .contentModificationDateKey]
                guard let walker = fm.enumerator(at: url, includingPropertiesForKeys: keys, options: []) else { return [] }
                var files: [CloudRemoteFile] = []
                for case let file as URL in walker {
                    try Task.checkCancellation()
                    let values = try file.resourceValues(forKeys: Set(keys))
                    if values.isSymbolicLink == true { continue }
                    if values.isDirectory == true {
                        // Game folders (a Vita or Wii U title) aren't offered yet; their files aren't separate games.
                        if file.lastPathComponent.hasPrefix(".") || RomIdentifier.launchFile(inGameFolder: file) != nil { walker.skipDescendants() }
                        continue
                    }
                    var name = file.lastPathComponent
                    // An iCloud Drive file that isn't on this device can be listed as ".Name.iso.icloud".
                    if name.hasPrefix("."), name.hasSuffix(".icloud"), name.count > 8 { name = String(name.dropFirst().dropLast(7)) }
                    let parts = file.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().pathComponents
                    let folder = parts.starts(with: base) ? Array(parts.dropFirst(base.count)) : []
                    let path = (folder + [name]).joined(separator: "/")
                    let size = Int64(values.totalFileSize ?? values.fileSize ?? 0)
                    let revision = values.contentModificationDate.map { String(Int($0.timeIntervalSince1970)) }
                    files.append(CloudRemoteFile(id: path, path: path, size: size, revision: revision))
                }
                return files
            }
        }
        if let error { throw error }
        return try result.get()
    }

    func download(_ file: CloudRemoteFile, to destination: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        guard !file.path.split(separator: "/").contains(where: { $0 == ".." }) else { throw SyncProblem("Invalid file path in the cloud folder.") }
        let source = root.appendingPathComponent(file.path)
        // Ask iCloud Drive (or the provider) for the file; the coordinated read below waits until it is here.
        try? fm.startDownloadingUbiquitousItem(at: source)
        try await Task.detached(priority: .userInitiated) { [fm] in
            var error: NSError?
            var result: Result<Void, Error> = .success(())
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: .withoutChanges, error: &error) { url in
                result = Result {
                    let input = try FileHandle(forReadingFrom: url)
                    defer { try? input.close() }
                    fm.createFile(atPath: destination.path, contents: nil)
                    let output = try FileHandle(forWritingTo: destination)
                    defer { try? output.close() }
                    var copied: Int64 = 0
                    while let chunk = try input.read(upToCount: 4 << 20), !chunk.isEmpty {
                        try Task.checkCancellation()
                        try output.write(contentsOf: chunk)
                        copied += Int64(chunk.count)
                        progress(copied)
                    }
                }
            }
            if let error { throw error }
            try result.get()
        }.value
    }
}

// MARK: - Accounts

/// The service no longer has the file (deleted, or no longer shared with Texel).
struct CloudGameMissing: LocalizedError {
    let service: SyncService
    var errorDescription: String? {
        String(format: "%@ no longer has this file. Refresh the game folder in Settings.".localized, service.title)
    }
}

/// A signed-in account's access token, refreshed from the refresh token Keychain keeps for the source.
final class CloudGameAccess {
    let service: SyncService
    private let account: UUID
    private let session: URLSession
    private let refreshToken: (UUID) throws -> String
    private var access: (token: String, expires: Date)?

    init(service: SyncService, account: UUID, session: URLSession, refreshToken: @escaping (UUID) throws -> String = SyncCredentials.read) {
        self.service = service
        self.account = account
        self.session = session
        self.refreshToken = refreshToken
    }

    func request(_ url: URL, method: String = "GET") async throws -> URLRequest {
        if access == nil || access!.expires <= Date() {
            let token = try await CloudToken.request(service, fields: [
                "grant_type": "refresh_token", "refresh_token": try refreshToken(account)
            ], session: session)
            access = (token.access_token, Date().addingTimeInterval(TimeInterval((token.expires_in ?? 3600) - 60)))
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer " + access!.token, forHTTPHeaderField: "Authorization")
        return request
    }

    func data(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        try check(response)
        return data
    }

    func check(_ response: URLResponse?) throws {
        guard let http = response as? HTTPURLResponse else { throw SyncProblem("The cloud service returned an unreadable response.") }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 { access = nil }
            if http.statusCode == 404 { throw CloudGameMissing(service: service) }
            throw SyncProblem(String(format: "%@ returned HTTP %lld. Check the connection and try again.".localized, service.title, http.statusCode))
        }
    }
}

/// Downloads a file with byte progress and cancellation. URLSession's async download has no progress.
final class CloudFileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<Void, Error>?
    private let destination: URL
    private let progress: @Sendable (Int64) -> Void
    private let check: (URLResponse?) throws -> Void
    private let lock = NSLock()

    private init(destination: URL, progress: @escaping @Sendable (Int64) -> Void, check: @escaping (URLResponse?) throws -> Void) {
        self.destination = destination
        self.progress = progress
        self.check = check
    }

    static func run(_ request: URLRequest, configuration: URLSessionConfiguration, to destination: URL,
                    check: @escaping (URLResponse?) throws -> Void, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let delegate = CloudFileDownload(destination: destination, progress: progress, check: check)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.lock.withLock { delegate.continuation = continuation }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    private func finish(_ result: Result<Void, Error>) {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(with: result)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        finish(Result {
            try check(downloadTask.response)
            let fm = FileManager.default
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: location, to: destination)
            let size = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            progress(size)
        })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure((error as? URLError)?.code == .cancelled ? CancellationError() : error))
        } else {
            finish(.failure(SyncProblem("The download stopped before the file arrived.")))
        }
    }
}

// MARK: - Google Drive

/// The folders and files the player picked in Google's own picker. Texel signs in with `drive.file`, so it sees only
/// what the player picked there (and never the rest of the Drive).
final class DriveGameStorage: CloudGameStorage {
    private let source: CloudGameSource
    private let access: CloudGameAccess
    private let configuration: URLSessionConfiguration
    private let api = "https://www.googleapis.com/drive/v3/files"
    static let folderType = "application/vnd.google-apps.folder"

    init(_ source: CloudGameSource, configuration: URLSessionConfiguration = .default,
         refreshToken: @escaping (UUID) throws -> String = SyncCredentials.read) {
        self.source = source
        self.configuration = configuration
        access = CloudGameAccess(service: .google, account: source.id, session: URLSession(configuration: configuration), refreshToken: refreshToken)
    }

    struct Item: Decodable { var id: String; var name: String; var mimeType: String?; var size: String?; var version: String? }
    private static let fields = "id,name,mimeType,size,version"

    func item(_ id: String) async throws -> Item {
        var url = URLComponents(string: api + "/" + id)!
        url.queryItems = [.init(name: "fields", value: Self.fields), .init(name: "supportsAllDrives", value: "true")]
        return try JSONDecoder().decode(Item.self, from: try await access.data(try await access.request(url.url!)))
    }

    func children(of folder: String) async throws -> [Item] {
        struct Page: Decodable { var files: [Item]; var nextPageToken: String? }
        var items: [Item] = []
        var cursor: String?
        repeat {
            try Task.checkCancellation()
            var url = URLComponents(string: api)!
            var query = ["q": "'\(folder)' in parents and trashed = false", "pageSize": "1000",
                         "fields": "nextPageToken,files(\(Self.fields))", "supportsAllDrives": "true", "includeItemsFromAllDrives": "true"]
            query["pageToken"] = cursor
            url.queryItems = query.sorted { $0.key < $1.key }.map(URLQueryItem.init)
            let page = try JSONDecoder().decode(Page.self, from: try await access.data(try await access.request(url.url!)))
            items += page.files
            cursor = page.nextPageToken
        } while cursor != nil
        return items
    }

    private func file(_ item: Item, path: String) -> CloudRemoteFile {
        CloudRemoteFile(id: item.id, path: path, size: Int64(item.size ?? "") ?? 0, revision: item.version)
    }

    func list() async throws -> [CloudRemoteFile] {
        var files: [CloudRemoteFile] = []
        var seen = Set<String>()
        // Each picked folder, down to 8 levels. Under drive.file, Drive returns the children Texel was given.
        func walk(_ folder: String, prefix: String, depth: Int) async throws {
            guard depth < 8 else { return }
            for item in try await children(of: folder) where seen.insert(item.id).inserted {
                let path = prefix.isEmpty ? item.name : prefix + "/" + item.name
                if item.mimeType == Self.folderType { try await walk(item.id, prefix: path, depth: depth + 1) }
                else if item.mimeType?.hasPrefix("application/vnd.google-apps.") != true { files.append(file(item, path: path)) }
            }
        }
        for folder in source.driveFolders ?? [] {
            let top = try await item(folder)
            seen.insert(top.id)
            try await walk(top.id, prefix: top.name, depth: 0)
        }
        for id in source.driveFiles ?? [] where !seen.contains(id) {
            do {
                let item = try await item(id)
                seen.insert(id)
                if item.mimeType == Self.folderType { try await walk(item.id, prefix: item.name, depth: 0) }
                else { files.append(file(item, path: item.name)) }
            } catch is CloudGameMissing {
                continue // The player deleted it from Drive.
            }
        }
        return files
    }

    func download(_ file: CloudRemoteFile, to destination: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        var url = URLComponents(string: api + "/" + file.id)!
        url.queryItems = [.init(name: "alt", value: "media"), .init(name: "supportsAllDrives", value: "true")]
        let request = try await access.request(url.url!)
        try await CloudFileDownload.run(request, configuration: configuration, to: destination, check: access.check, progress: progress)
    }
}

// MARK: - Dropbox

final class DropboxGameStorage: CloudGameStorage {
    private let source: CloudGameSource
    private let access: CloudGameAccess
    private let configuration: URLSessionConfiguration

    init(_ source: CloudGameSource, configuration: URLSessionConfiguration = .default,
         refreshToken: @escaping (UUID) throws -> String = SyncCredentials.read) {
        self.source = source
        self.configuration = configuration
        access = CloudGameAccess(service: .dropbox, account: source.id, session: URLSession(configuration: configuration), refreshToken: refreshToken)
    }

    struct Entry: Decodable {
        var tag: String
        var id: String?
        var name: String
        var path_display: String?
        var size: Int64?
        var rev: String?
        enum CodingKeys: String, CodingKey { case tag = ".tag", id, name, path_display, size, rev }
    }

    private func rpc(_ endpoint: String, _ body: [String: Any]) async throws -> Data {
        var request = try await access.request(URL(string: "https://api.dropboxapi.com/2/files/" + endpoint)!, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await access.data(request)
    }

    /// Everything under `path` (recursive) or just its direct entries.
    func entries(_ path: String, recursive: Bool) async throws -> [Entry] {
        struct Page: Decodable { var entries: [Entry]; var has_more: Bool; var cursor: String }
        var result: [Entry] = []
        var page = try JSONDecoder().decode(Page.self, from: try await rpc("list_folder", ["path": path, "recursive": recursive, "limit": 2000]))
        result += page.entries
        while page.has_more {
            try Task.checkCancellation()
            page = try JSONDecoder().decode(Page.self, from: try await rpc("list_folder/continue", ["cursor": page.cursor]))
            result += page.entries
        }
        return result
    }

    func list() async throws -> [CloudRemoteFile] {
        let base = source.dropboxPath ?? ""
        return try await entries(base, recursive: true).compactMap { entry in
            guard entry.tag == "file", let display = entry.path_display, let id = entry.id else { return nil }
            var path = display
            if !base.isEmpty, path.lowercased().hasPrefix(base.lowercased() + "/") { path = String(path.dropFirst(base.count + 1)) }
            path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return CloudRemoteFile(id: id, path: path, size: entry.size ?? 0, revision: entry.rev)
        }
    }

    func download(_ file: CloudRemoteFile, to destination: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        var request = try await access.request(URL(string: "https://content.dropboxapi.com/2/files/download")!, method: "POST")
        let args = try JSONSerialization.data(withJSONObject: ["path": file.id])
        request.setValue(String(decoding: args, as: UTF8.self), forHTTPHeaderField: "Dropbox-API-Arg")
        try await CloudFileDownload.run(request, configuration: configuration, to: destination, check: access.check, progress: progress)
    }
}
