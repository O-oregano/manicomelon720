import CryptoKit
import Foundation
import Observation

/// Games players have reported problems with (Hernan, 8 Dec 2026): a gentle notice on the game, never a block.
///
/// The list is curated from the player reports, crash reports and our own tests each time the support routine reviews
/// the game status, built by `Tools/known-issues/build_known_issues.py`, bundled as `known-issues.json` and published at
/// `https://intrapixel.com/texel/known-issues.json` so it can change between app updates. Games are listed by a short
/// hash of their ID or title rather than by name.
struct KnownIssueList: Decodable, Equatable {
    var version: Int
    /// The day the list was built ("2026-12-08"); a newer download replaces an older copy.
    var updated: String
    /// Model identifier → the name players know ("iPhone14,5" → "iPhone 13").
    var deviceNames: [String: String]
    var games: [KnownIssue]

    static let empty = KnownIssueList(version: 1, updated: "", deviceNames: [:], games: [])

    private enum Keys: String, CodingKey { case version, updated, deviceNames, games }

    init(version: Int, updated: String, deviceNames: [String: String], games: [KnownIssue]) {
        self.version = version
        self.updated = updated
        self.deviceNames = deviceNames
        self.games = games
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        updated = try c.decodeIfPresent(String.self, forKey: .updated) ?? ""
        deviceNames = try c.decodeIfPresent([String: String].self, forKey: .deviceNames) ?? [:]
        // An entry this version can't read (a new kind of problem) is skipped, not the whole list.
        games = (try c.decodeIfPresent([Lenient].self, forKey: .games) ?? []).compactMap(\.issue)
    }

    private struct Lenient: Decodable {
        let issue: KnownIssue?
        init(from decoder: Decoder) throws { issue = try? KnownIssue(from: decoder) }
    }

    static func decode(_ data: Data) -> KnownIssueList? { try? JSONDecoder().decode(KnownIssueList.self, from: data) }

    /// The entry for a game, if it is listed and not fixed in this version of Texel.
    func issue(forKeys keys: Set<String>, appVersion: String) -> KnownIssue? {
        games.first { game in
            !keys.isDisjoint(with: game.keys) && !(game.fixedIn.map { KnownIssue.version(appVersion, isAtLeast: $0) } ?? false)
        }
    }
}

struct KnownIssue: Decodable, Equatable {
    enum Problem: String, Decodable {
        case wontStart, crashes, freezes, slow, graphics, audio, saves

        var title: String {
            switch self {
            case .wontStart: "This game may not start"
            case .crashes: "This game may close while playing"
            case .freezes: "This game may freeze"
            case .slow: "This game may run slowly"
            case .graphics: "This game may show picture problems"
            case .audio: "This game may have sound problems"
            case .saves: "This game may have trouble saving"
            }
        }
    }

    /// Hashes of the game's IDs and title (see `KnownIssue.key`).
    let keys: [String]
    let problem: Problem
    /// Model identifiers or names where players saw it; empty when it was seen everywhere or the model isn't known.
    let devices: [String]
    let reports: Int
    /// The Texel version that fixes it, when a fix is done but not every player has it yet.
    let fixedIn: String?

    private enum Keys: String, CodingKey { case keys, problem, devices, reports, fixedIn }

    init(keys: [String], problem: Problem, devices: [String] = [], reports: Int = 1, fixedIn: String? = nil) {
        self.keys = keys
        self.problem = problem
        self.devices = devices
        self.reports = reports
        self.fixedIn = fixedIn
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        keys = try c.decode([String].self, forKey: .keys)
        problem = try c.decode(Problem.self, forKey: .problem)
        devices = try c.decodeIfPresent([String].self, forKey: .devices) ?? []
        reports = try c.decodeIfPresent(Int.self, forKey: .reports) ?? 1
        fixedIn = try c.decodeIfPresent(String.self, forKey: .fixedIn)
    }

    // MARK: Matching

    /// The first 16 hex characters of SHA-256 of "<console>|id:<ID>" or "<console>|title:<normalized title>".
    /// `Tools/known-issues/build_known_issues.py` writes the same keys.
    static func key(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func keys(system: GameSystem, ids: [String], titles: [String]) -> Set<String> {
        var keys = Set(ids.filter { !$0.isEmpty }.map { key("\(system.rawValue)|id:\($0.uppercased())") })
        for title in titles {
            let name = GameCompatibility.normalized(title)
            if !name.isEmpty { keys.insert(key("\(system.rawValue)|title:\(name)")) }
        }
        return keys
    }

    /// Compares dotted versions ("1.0.10" is after "1.0.9").
    static func version(_ version: String, isAtLeast other: String) -> Bool {
        func parts(_ text: String) -> [Int] {
            text.split(separator: " ").first.map { $0.split(separator: ".").map { Int($0) ?? 0 } } ?? []
        }
        let a = parts(version), b = parts(other)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0, y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return true
    }

    /// The models to name in the notice, and whether the player's own model is one of them.
    func reportedDevices(names: [String: String], thisModel: String) -> (names: [String], includesThisModel: Bool) {
        let thisName = names[thisModel]
        var seen = Set<String>(), shown: [String] = [], mine = false
        for device in devices {
            let name = names[device] ?? device
            if device == thisModel || name == thisName { mine = true }
            if seen.insert(name).inserted { shown.append(name) }
        }
        return (shown, mine)
    }
}

/// The list the app uses: the last good download, or the bundled copy, whichever is newer. Refreshed at most once a
/// day, quietly; without a connection the notice still works from the copy on the device.
@MainActor @Observable
final class KnownIssueStore {
    static let shared = KnownIssueStore()

    nonisolated static let remoteURL = URL(string: "https://intrapixel.com/texel/known-issues.json")!
    nonisolated static let cacheURL = TVStorage.supportDirectory.appending(path: "known-issues.json")
    nonisolated static let bundledURL = Bundle.main.url(forResource: "known-issues", withExtension: "json")
    private static let checkedKey = "knownIssues.lastCheck"
    private static let dismissedKey = "knownIssues.dismissed"

    private(set) var list: KnownIssueList
    private(set) var dismissed: Set<String>
    private let defaults: UserDefaults
    private var refreshing = false

    init(defaults: UserDefaults = .standard, cacheURL: URL = KnownIssueStore.cacheURL,
         bundledURL: URL? = KnownIssueStore.bundledURL) {
        self.defaults = defaults
        list = Self.newest(cacheURL: cacheURL, bundledURL: bundledURL)
        dismissed = Set(defaults.stringArray(forKey: Self.dismissedKey) ?? [])
    }

    static func newest(cacheURL: URL, bundledURL: URL?) -> KnownIssueList {
        let cached = (try? Data(contentsOf: cacheURL)).flatMap(KnownIssueList.decode)
        let bundled = bundledURL.flatMap { try? Data(contentsOf: $0) }.flatMap(KnownIssueList.decode)
        switch (cached, bundled) {
        case let (c?, b?): return c.updated >= b.updated ? c : b
        case let (c?, nil): return c
        case let (nil, b?): return b
        default: return .empty
        }
    }

    /// IDs read from each game's file, so the notice can draw nothing at all until there is something to show.
    @ObservationIgnored private var lookingUp = Set<UUID>()
    private var idsByGame: [UUID: [String]] = [:]

    /// The entry for a library game. The first call reads the game's IDs in the background and returns nil; the view
    /// updates when they arrive.
    func issue(for game: Game, file: URL) -> KnownIssue? {
        guard let ids = idsByGame[game.id] else {
            if lookingUp.insert(game.id).inserted {
                let system = game.system
                Task {
                    let ids = await Task.detached(priority: .utility) { GameCompatibility.ids(of: file, system: system) }.value
                    idsByGame[game.id] = ids
                    lookingUp.remove(game.id)
                    await refreshIfDue()
                }
            }
            return nil
        }
        return issue(system: game.system, ids: ids, titles: [game.title, game.originalName ?? ""])
    }

    func issue(system: GameSystem, ids: [String], titles: [String]) -> KnownIssue? {
        list.issue(forKeys: KnownIssue.keys(system: system, ids: ids, titles: titles),
                   appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")
    }

    /// Hidden for this game until the problem changes.
    func isDismissed(_ issue: KnownIssue) -> Bool { dismissed.contains(Self.dismissal(issue)) }

    func dismiss(_ issue: KnownIssue) {
        dismissed.insert(Self.dismissal(issue))
        defaults.set(Array(dismissed), forKey: Self.dismissedKey)
    }

    /// The start-of-play banner: once per game for each version of the list, and never once the notice was hidden.
    func shouldShowAtStart(_ issue: KnownIssue) -> Bool {
        !isDismissed(issue) && !(defaults.stringArray(forKey: Self.shownKey) ?? []).contains(shownMark(issue))
    }

    func markShownAtStart(_ issue: KnownIssue) {
        var marks = defaults.stringArray(forKey: Self.shownKey) ?? []
        marks.append(shownMark(issue))
        defaults.set(Array(marks.suffix(300)), forKey: Self.shownKey)
    }

    private func shownMark(_ issue: KnownIssue) -> String { Self.dismissal(issue) + ":" + list.updated }
    private static let shownKey = "knownIssues.shownAtStart"

    private static func dismissal(_ issue: KnownIssue) -> String { "\(issue.keys.first ?? ""):\(issue.problem.rawValue)" }

    /// Downloads the list if a day has passed since the last try.
    func refreshIfDue(session: URLSession = .shared) async {
        let last = defaults.double(forKey: Self.checkedKey)
        guard !refreshing, Date().timeIntervalSince1970 - last > 24 * 3600 else { return }
        refreshing = true
        defer { refreshing = false }
        defaults.set(Date().timeIntervalSince1970, forKey: Self.checkedKey)
        var request = URLRequest(url: Self.remoteURL, cachePolicy: .reloadRevalidatingCacheData, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let fresh = KnownIssueList.decode(data), fresh.updated >= list.updated else { return }
        try? FileManager.default.createDirectory(at: Self.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.cacheURL, options: .atomic)
        list = fresh
    }
}
