import SwiftUI

/// A game's page › Controls: change this game's buttons (the same editor as the pause menu's Controller buttons), see the
/// controller in 3D, or choose the profile the game uses. Hernan couldn't find where to remap a controller from a game's
/// page (18 Dec 2026: "I think that UI should be more obvious"); the tile used to be a menu that only chose a profile.
/// Works with touch and with the controller alone: the d-pad moves, A chooses, B closes.
struct GameControlsSheet: View {
    let game: Game

    @Environment(MappingStore.self) private var mappings
    @Environment(ProStore.self) private var pro
    @Environment(ControllerManager.self) private var pad
    @Environment(\.dismiss) private var dismiss
    @State private var focus = Row.mapButtons
    @State private var showEditor = false
    @State private var showGuide = false
    @State private var paywallFeature: ProFeature?

    enum Row: Hashable {
        case mapButtons, guide, console, profile(UUID)
        var id: String {
            switch self {
            case .mapButtons: "mapButtons"
            case .guide: "guide"
            case .console: "console"
            case .profile(let id): "profile.\(id.uuidString)"
            }
        }
    }

    private var profiles: [MappingProfile] { mappings.profiles(for: game.system) }
    private var rows: [Row] { [.mapButtons, .guide, .console] + profiles.map { .profile($0.id) } }
    /// The profile chosen for this game alone counts only with Pro, as when the game starts (`MappingStore.active`).
    private var ownChoice: UUID? { pro.isPro ? mappings.choice(for: game)?.id : nil }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                List {
                    Section {
                        navRow(.mapButtons, "Map controller buttons…", symbol: "gamecontroller.fill") { showEditor = true }
                        navRow(.guide, "See it in 3D", symbol: "cube.transparent") { showGuide = true }
                    } footer: {
                        Text(verbatim: mappings.editSummary(for: game, isPro: pro.isPro))
                    }
                    Section {
                        choiceRow(.console, title: String(format: "Use the %@ profile".localized, game.system.name),
                                  checked: ownChoice == nil, showsPro: false) { choose(nil) }
                        ForEach(profiles) { profile in
                            choiceRow(.profile(profile.id), title: profile.name, checked: ownChoice == profile.id,
                                      showsPro: !pro.isPro) { choose(profile) }
                        }
                    } header: {
                        Text("Profile for this game")
                    } footer: {
                        if !pro.isPro { Text("With Texel Pro, a game can use a profile of its own.") }
                    }
                }
                .onChange(of: focus) { _, row in
                    if pad.isConnected { withAnimation { scroll.scrollTo(row.id, anchor: .center) } }
                }
            }
            .navigationTitle("Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("gameControls.done")
                }
            }
            // The editor closes back to the game's page, where the controller's focus is still on Controls.
            .sheet(isPresented: $showEditor, onDismiss: { dismiss() }) {
                Group { ControllerButtonsSheet(game: game) }.texelEnvironment()
            }
            .fullScreenCover(isPresented: $showGuide) {
                Group { ControllerGuideSheet(system: game.system, game: game) }.texelEnvironment()
            }
            .sheet(item: $paywallFeature) { feature in Group { PaywallView(highlight: feature) }.texelEnvironment() }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("gameControls.sheet")
        .onAppear { pad.push("game-controls", capturesMenu: true, handle) }
        .onDisappear { pad.pop("game-controls") }
    }

    // MARK: Rows

    private func isFocused(_ row: Row) -> Bool { pad.isConnected && focus == row }

    private func navRow(_ row: Row, _ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            focus = row
            action()
        } label: {
            HStack {
                Label(title.localized, systemImage: symbol).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("gameControls.\(row.id)")
        .accessibilityAddTraits(isFocused(row) ? .isSelected : [])
        .listRowBackground(isFocused(row) ? Theme.brand.opacity(0.16) : nil)
        .id(row.id)
    }

    private func choiceRow(_ row: Row, title: String, checked: Bool, showsPro: Bool, action: @escaping () -> Void) -> some View {
        Button {
            focus = row
            action()
        } label: {
            HStack {
                Text(verbatim: title)
                Spacer()
                if showsPro { ProBadge().accessibilityLabel(Text("Texel Pro")) }
                if checked { Image(systemName: "checkmark").foregroundStyle(Theme.brand).accessibilityHidden(true) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("gameControls.\(row.id)")
        .accessibilityAddTraits(checked ? .isSelected : [])
        .listRowBackground(isFocused(row) ? Theme.brand.opacity(0.16) : nil)
        .id(row.id)
    }

    /// The same rules as the menu this replaced: the console's profile is free; a profile of the game's own needs Pro,
    /// and without it the paywall opens.
    private func choose(_ profile: MappingProfile?) {
        guard let profile else {
            mappings.setChoice(nil, for: game)
            return
        }
        if pro.isPro { mappings.setChoice(profile, for: game) } else { paywallFeature = .mapping }
    }

    private func activate(_ row: Row) {
        switch row {
        case .mapButtons: showEditor = true
        case .guide: showGuide = true
        case .console: choose(nil)
        case .profile(let id): choose(mappings.profile(id))
        }
    }

    // MARK: Controller

    private func handle(_ command: PadCommand) {
        // The editor and the 3D guide take the controller themselves while they are up.
        if showEditor || showGuide { return }
        if paywallFeature != nil {
            if command == .back { paywallFeature = nil }
            return
        }
        let rows = rows
        guard let index = rows.firstIndex(of: focus) else { focus = .mapButtons; return }
        switch command {
        case .up, .left: focus = rows[max(0, index - 1)]
        case .down, .right: focus = rows[min(index + 1, rows.count - 1)]
        case .confirm: activate(focus)
        case .back: dismiss()
        default: break
        }
    }
}

extension MappingStore {
    /// What Map controller buttons changes for this game, in a sentence: the console's buttons, or the game's own profile
    /// when it has one (with Pro). The editor changes the profile in force (`ControllerButtonsSheet.editableProfile`).
    func editSummary(for game: Game, isPro: Bool) -> String {
        if isPro, let own = choice(for: game) {
            return String(format: "Changes this game's own profile, %@.".localized, own.name)
        }
        return String(format: "Changes the buttons of every %@ game that doesn't have its own profile.".localized, game.system.name)
    }
}
