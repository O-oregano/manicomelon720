import GameController

/// What Texel Pro adds on Apple TV (Hernan, 18 Dec 2026). The TV app is free to download and play: every console the
/// iPhone app plays for free, with no time limit. Pro is the same entitlement as on iPhone and iPad (monthly, yearly
/// or Lifetime, one purchase, Restore on either), so whatever Pro unlocks there unlocks here too, plus these extras:
/// players 3 and 4, Ultra resolution, and Send Everything from the iPhone (`SendToAppleTVSheet`).

/// Local multiplayer: players 1 and 2 are free, 3 and 4 need Pro.
enum TVPlayers {
    static let freeCount = 2

    /// The controller seats the game gets: without Pro, seats past the free ones stay empty.
    static func seats(_ seats: [GCController?], isPro: Bool) -> [GCController?] {
        guard !isPro else { return seats }
        return seats.enumerated().map { $0.offset < freeCount ? $0.element : nil }
    }

    /// Whether a connected controller sits in a seat that needs Pro.
    static func hasLockedPlayers(_ seats: [GCController?], isPro: Bool) -> Bool {
        !isPro && seats.dropFirst(freeCount).contains { $0 != nil }
    }
}

/// Settings › Resolution on Apple TV. Standard and Sharp are what the iPhone offers for free (its Balanced and
/// Quality profiles); Ultra is a TV extra one step above the iPhone's highest choice, for the TV's larger screen.
enum TVResolution: String, CaseIterable {
    case standard = "Standard"
    case sharp = "Sharp"
    case ultra = "Ultra"

    static let preferenceKey = "texel.tv.resolution"

    var isPro: Bool { self == .ultra }

    var title: String {
        switch self {
        case .standard: "Standard".localized
        case .sharp: "Sharp".localized
        case .ultra: "Ultra".localized
        }
    }

    /// The saved choice as it applies now: Ultra without Pro plays at Sharp.
    static func resolved(_ raw: String, isPro: Bool) -> TVResolution {
        let choice = TVResolution(rawValue: raw) ?? .standard
        return choice.isPro && !isPro ? .sharp : choice
    }

    /// Core options on top of the game's own. Standard sets none (Texel's usual values).
    func coreOptions(for kind: LibretroCore.Kind) -> [String: String] {
        switch self {
        case .standard: return [:]
        case .sharp: return PerformanceProfile.quality.coreOptions(for: kind)
        case .ultra:
            guard let step = Self.ultraSteps[kind] else { return PerformanceProfile.quality.coreOptions(for: kind) }
            return [step.key: step.value]
        }
    }

    /// Ultra for each engine the TV plays at a choice of resolutions: one step above the iPhone's highest
    /// (`GamePreferences.resolutions(for:)`). GameCube and Wii stay at 3x, the iPhone's highest, because Texel's Dolphin
    /// options are only confirmed up to 3.
    static let ultraSteps: [LibretroCore.Kind: (key: String, value: String)] = [
        .dolphin: ("dolphin_efb_scale", "3"),
        .ppsspp: ("ppsspp_internal_resolution", "1920x1088"),
        .mupen: ("mupen64plus-43screensize", "1280x960"),
        .flycast: ("reicast_internal_resolution", "2560x1920"),
    ]
}
