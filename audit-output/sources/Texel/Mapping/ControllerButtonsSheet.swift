import SwiftUI

/// Pause menu › Controller buttons: the mapping for the running game, changed without leaving it. The same editor opens
/// outside play from the game's page (Controls › Map controller buttons) and from Game settings; nothing here needs a
/// running game, and the players apply the changes when it closes (`applyControllerPreference`).
/// The player picks the profile this game uses, remaps buttons (by pressing a button or moving a stick/d-pad),
/// configures left/right sticks (swap, d-pad, buttons, invert, dead zone, sensitivity), d-pad, analog triggers,
/// and chooses what opens the game menu. Works with the controller alone (d-pad, A, B) and by touch.
struct ControllerButtonsSheet: View {
    let game: Game

    @Environment(MappingStore.self) private var mappings
    @Environment(ProStore.self) private var pro
    @Environment(ControllerManager.self) private var pad
    @Environment(\.dismiss) private var dismiss
    @AppStorage(MenuTrigger.preferenceKey) private var globalTrigger = MenuTrigger.menuButton
    /// Settings › Controller › Rewind with, for every game.
    @AppStorage(RewindShortcut.preferenceKey) private var globalRewind = RewindShortcut.triggers
    /// Settings › Controller › PlayStation 2: Rewind with, which PS2 games use instead.
    @AppStorage(RewindShortcut.ps2PreferenceKey) private var ps2Rewind = RewindShortcut.off
    @State private var focus = Row.profile
    @State private var picker: Row?
    @State private var optionFocus = ""
    @State private var subScreen: SubScreen?
    @State private var subFocus = SubRow.role
    /// The console button waiting for a controller button press or stick/d-pad move.
    @State private var capturing: RetroPad?
    @State private var captureTimeout: Task<Void, Never>?
    @State private var paywallFeature: ProFeature?
    /// The shortcut waiting for its button or buttons.
    @State private var capturingHotkey: HotkeyAction?
    @State private var showGuide = false

    enum Row: Hashable, Identifiable {
        case guide, profile, menuTrigger, rewindShortcut
        case leftStick, rightStick, dpad, swapSticks, analogTriggers
        case button(RetroPad), hotkey(HotkeyAction), reset
        var id: String {
            switch self {
            case .guide: "guide"
            case .hotkey(let action): "hotkey.\(action.rawValue)"
            case .profile: "profile"
            case .menuTrigger: "menuTrigger"
            case .rewindShortcut: "rewindShortcut"
            case .leftStick: "leftStick"
            case .rightStick: "rightStick"
            case .dpad: "dpad"
            case .swapSticks: "swapSticks"
            case .analogTriggers: "analogTriggers"
            case .button(let button): "button.\(button.rawValue)"
            case .reset: "reset"
            }
        }
    }

    enum SubScreen: Hashable, Identifiable {
        case stick(ConsoleStick)
        case dpad
        var id: String {
            switch self {
            case .stick(let s): "stick.\(s.rawValue)"
            case .dpad: "dpad"
            }
        }
    }

    enum SubRow: Hashable, Identifiable {
        case role, n64Preset, direction(StickDirection), invertX, invertY, deadZone, sensitivity
        var id: String {
            switch self {
            case .role: "role"
            case .n64Preset: "n64Preset"
            case .direction(let d): "dir.\(d.rawValue)"
            case .invertX: "invertX"
            case .invertY: "invertY"
            case .deadZone: "deadZone"
            case .sensitivity: "sensitivity"
            }
        }
    }

    private struct Choice: Identifiable {
        let id: String
        let title: String
        var detail: String?
        var pro = false
        /// Shown, but it can't be chosen here (a rewind shortcut the menu already uses).
        var disabled = false
    }

    private var system: GameSystem { game.system }
    private var active: MappingProfile? { mappings.active(for: game, isPro: pro.isPro) }
    private var rows: [Row] {
        var list: [Row] = [.guide, .profile, .menuTrigger]
        if system.hasRewindScreen { list.append(.rewindShortcut) }
        list += [.leftStick, .rightStick, .dpad]
        if system.hasExtendedPad { list.append(.swapSticks) }
        if system.hasAnalogTriggers { list.append(.analogTriggers) }
        list += system.padButtons.map { .button($0.button) }
        if offersHotkeys { list += HotkeyAction.allCases.map(Row.hotkey) }
        if active != nil { list.append(.reset) }
        return list
    }
    private var trigger: MenuTrigger { active?.menuTrigger(global: globalTrigger) ?? globalTrigger }
    /// Save state and Load state on a controller button, on the consoles that save states.
    private var offersHotkeys: Bool { system.supportsSaveStates }
    private var focusedHotkey: HotkeyAction? {
        if case .hotkey(let action) = focus, isFocused(focus) { return action }
        return nil
    }

    private var needsProForNewProfile: Bool {
        !pro.isPro && mappings.profiles(for: system).count >= MappingStore.freeProfilesPerSystem
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                List {
                    Section {
                        Button {
                            focus = .guide
                            showGuide = true
                        } label: {
                            HStack {
                                Label("See it in 3D", systemImage: "cube.transparent").foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("controllerButtons.guide")
                        .listRowBackground(isFocused(.guide) ? Theme.brand.opacity(0.16) : nil)
                        .id(Row.guide.id)
                    } footer: {
                        Text("The console’s own controller next to yours. Press a button to see what it does, or tap one to change it.")
                    }
                    Section {
                        choiceRow(.profile, "Profile")
                        choiceRow(.menuTrigger, "Open the game menu with")
                    } footer: {
                        Text(verbatim: trigger.summary.localized + " " + (active == nil
                            ? "Saved for every game, as in Settings.".localized
                            : String(format: "Saved in the profile %@.".localized, active!.name)))
                    }
                    if system.hasRewindScreen {
                        Section {
                            choiceRow(.rewindShortcut, "Rewind with")
                        } footer: {
                            Text(verbatim: rewindFooter)
                        }
                    }
                    Section {
                        controlNavRow(.leftStick, "Left stick", summary: stickSummary(active?.leftStick ?? StickMapping())) {
                            openSubScreen(.stick(.left))
                        }
                        controlNavRow(.rightStick, "Right stick", summary: stickSummary(active?.rightStick ?? StickMapping())) {
                            openSubScreen(.stick(.right))
                        }
                        controlNavRow(.dpad, "D-pad", summary: dpadSummary(active?.dpad ?? DPadMapping())) {
                            openSubScreen(.dpad)
                        }
                        if system.hasExtendedPad {
                            toggleRow(.swapSticks, "Swap left and right stick", isOn: active?.areSticksSwapped ?? false) {
                                mutateProfile { $0.toggleSwapSticks() }
                            }
                        }
                        if system.hasAnalogTriggers {
                            toggleRow(.analogTriggers, "Analog triggers", isOn: active?.analogTriggers ?? true) {
                                mutateProfile { $0.analogTriggers.toggle() }
                            }
                        }
                    } header: {
                        Text("Sticks and d-pad")
                    }
                    Section {
                        ForEach(system.padButtons, id: \.button) { entry in buttonRow(entry.button, entry.name) }
                    } header: {
                        Text(verbatim: String(format: "%@ button ← controller button".localized, system.name))
                    } footer: {
                        Text("Choose a button, then press a controller button or move a stick or d-pad to assign it.")
                    }
                    if offersHotkeys {
                        HotkeySection(profile: active ?? MappingProfile(name: "", system: system), focused: focusedHotkey,
                                      capturing: $capturingHotkey)
                    }
                    if let active {
                        Section {
                            Button("Reset to the standard layout", role: .destructive) { reset(active) }
                                .disabled(active.isStandard)
                                .listRowBackground(isFocused(.reset) ? Theme.brand.opacity(0.16) : nil)
                                .id(Row.reset.id)
                        }
                    }
                }
                .onChange(of: focus) { _, row in
                    if pad.isConnected { withAnimation { scroll.scrollTo(row.id, anchor: .center) } }
                }
            }
            .overlay { if let capturing { captureCard(capturing) } }
            .hotkeyCapture($capturingHotkey, profile: active ?? MappingProfile(name: "", system: system)) { change in mutateProfile(change) }
            .fullScreenCover(isPresented: $showGuide) {
                Group { ControllerGuideSheet(system: system, game: game) }.texelEnvironment()
            }
            .navigationTitle("Controller buttons")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("controllerButtons.done") }
            }
            .navigationDestination(item: $picker) { row in choiceList(row) }
            .navigationDestination(item: $subScreen) { screen in subScreenView(screen) }
            .sheet(item: $paywallFeature) { presented in Group { PaywallView(highlight: presented) }.texelEnvironment() }
        }
        .accessibilityIdentifier("controllerButtons.sheet")
        // The Menu button stays here: outside play it would toggle the quick panel behind this sheet; in play the player
        // ignores it while this sheet is up.
        .onAppear { pad.push("controller-buttons", capturesMenu: true, handle) }
        .onDisappear {
            stopCapture()
            pad.pop("controller-buttons")
        }
    }

    // MARK: Summaries

    private func stickSummary(_ stick: StickMapping) -> String {
        var parts = [stick.target.title.localized]
        if stick.invertX || stick.invertY {
            let axes = [stick.invertX ? "X" : nil, stick.invertY ? "Y" : nil].compactMap { $0 }.joined(separator: "/")
            parts.append(String(format: "Invert %@".localized, axes))
        }
        if stick.deadZone > 0 {
            parts.append(String(format: "DZ %lld%%".localized, Int((stick.deadZone * 100).rounded())))
        }
        if abs(stick.sensitivity - 1) > 0.01 {
            parts.append("\(Int((stick.sensitivity * 100).rounded()))%")
        }
        return parts.joined(separator: " · ")
    }

    private func dpadSummary(_ dpad: DPadMapping) -> String {
        dpad.target.title.localized
    }

    // MARK: Rows

    private func isFocused(_ row: Row) -> Bool { pad.isConnected && focus == row && picker == nil && subScreen == nil }

    private func choiceRow(_ row: Row, _ title: String) -> some View {
        let current = choices(row).first { $0.id == selected(row) }?.title ?? ""
        return Button { open(row) } label: {
            HStack {
                Text(title.localized)
                Spacer()
                Text(current.localized).foregroundStyle(.secondary)
                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title.localized)
        .accessibilityValue(current.localized)
        .accessibilityIdentifier("controllerButtons.\(row.id)")
        .listRowBackground(isFocused(row) ? Theme.brand.opacity(0.16) : nil)
        .id(row.id)
    }

    private func controlNavRow(_ row: Row, _ title: String, summary: String, action: @escaping () -> Void) -> some View {
        Button {
            focus = row
            action()
        } label: {
            HStack {
                Text(title.localized)
                Spacer()
                Text(summary).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("controllerButtons.\(row.id)")
        .listRowBackground(isFocused(row) ? Theme.brand.opacity(0.16) : nil)
        .id(row.id)
    }

    private func toggleRow(_ row: Row, _ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button {
            focus = row
            action()
        } label: {
            HStack {
                Text(title.localized)
                Spacer()
                Text(isOn ? "On".localized : "Off".localized).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("controllerButtons.\(row.id)")
        .listRowBackground(isFocused(row) ? Theme.brand.opacity(0.16) : nil)
        .id(row.id)
    }

    private func buttonRow(_ button: RetroPad, _ name: String) -> some View {
        let profile = active
        let sources = profile.map { $0.sources(for: button) } ?? PadSource.allCases.filter { $0.standardTarget(for: system) == button }
        var presses = profile?.controlLabels(for: button) ?? sources.map { $0.title.localized }
        // Menu presses Start: a quick press with Hold Menu, as long as it is held with another trigger.
        if button == menuTarget { presses.append("Menu".localized) }
        let notes = sources.compactMap { source in trigger.note(for: source).map { "\(source.glyph): \($0.localized)" } }
        let row = Row.button(button)
        return Button { startCapture(button) } label: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name.localized)
                    ForEach(notes, id: \.self) { Text($0).font(.footnote).foregroundStyle(.orange) }
                }
                Spacer()
                Text(presses.isEmpty ? "—" : presses.joined(separator: ", "))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("controllerButtons.\(row.id)")
        .listRowBackground(isFocused(row) ? Theme.brand.opacity(0.16) : nil)
        .id(row.id)
    }

    /// The rewind shortcut this console's games use: the PS2 choice on PS2, the global one elsewhere. Editing it here
    /// edits that same setting.
    private var rewindChoice: RewindShortcut {
        get { RewindShortcut.hasOwnChoice(system) ? ps2Rewind : globalRewind }
        nonmutating set { if RewindShortcut.hasOwnChoice(system) { ps2Rewind = newValue } else { globalRewind = newValue } }
    }

    /// What the rewind shortcut does in this game, or why it doesn't open rewind here.
    private var rewindFooter: String {
        let resolved = rewindChoice.resolved(system: system, profile: active, menu: trigger, buttons: padButtons)
        let saved = RewindShortcut.hasOwnChoice(system) ? "Saved for every PlayStation 2 game, as in Settings." : "Saved for every game, as in Settings."
        if rewindChoice == .off || resolved != nil {
            return rewindChoice.summary.localized + " " + saved.localized
        }
        return rewindUnavailableReason(rewindChoice).localized + " " + "Rewind stays in the game menu and on the on-screen button.".localized
    }

    private var padButtons: RewindPadButtons {
        pad.boundExtendedGamepad.map(RewindPadButtons.init(pad:)) ?? .all
    }

    /// Why a rewind shortcut can't open rewind in this game.
    private func rewindUnavailableReason(_ option: RewindShortcut) -> String {
        if option.collides(with: trigger) { return "The game menu opens with these buttons." }
        if !option.isAvailable(on: padButtons) { return "This controller doesn't have these buttons." }
        if option == .triggers { return "This console's games, or this layout, use L2 and R2." }
        return option.summary
    }

    /// The console button the controller's Menu button presses when something else opens the menu.
    private var menuTarget: RetroPad { system == .wii ? .r : .start }

    // MARK: Stick & D-pad Sub-screens

    private func openSubScreen(_ screen: SubScreen) {
        subFocus = .role
        subScreen = screen
    }

    private func subRows(for screen: SubScreen) -> [SubRow] {
        switch screen {
        case .stick(let which):
            let stick = active?.stick(which) ?? StickMapping()
            var list: [SubRow] = [.role]
            if system == .n64 && which == .right { list.append(.n64Preset) }
            if stick.target == .buttons {
                list += StickDirection.allCases.map(SubRow.direction)
            }
            list += [.invertX, .invertY, .deadZone, .sensitivity]
            return list
        case .dpad:
            let dpad = active?.dpad ?? DPadMapping()
            var list: [SubRow] = [.role]
            if dpad.target == .buttons {
                list += StickDirection.allCases.map(SubRow.direction)
            }
            return list
        }
    }

    @ViewBuilder
    private func subScreenView(_ screen: SubScreen) -> some View {
        switch screen {
        case .stick(let which): stickSubScreen(which)
        case .dpad: dpadSubScreen()
        }
    }

    private func stickTargetBinding(_ which: ConsoleStick) -> Binding<StickTarget> {
        Binding(
            get: { active?.stick(which).target ?? .standard },
            set: { val in mutateProfile { p in var s = p.stick(which); s.target = val; p.setStick(s, for: which) } }
        )
    }

    private func stickDirectionBinding(_ which: ConsoleStick, _ dir: StickDirection) -> Binding<Int> {
        Binding(
            get: { active?.stick(which).button(for: dir).map { Int($0.rawValue) } ?? -1 },
            set: { raw in
                mutateProfile { p in
                    var s = p.stick(which)
                    s.setButton(raw < 0 ? nil : RetroPad(rawValue: UInt32(raw)), for: dir)
                    p.setStick(s, for: which)
                }
            }
        )
    }

    private func stickInvertXBinding(_ which: ConsoleStick) -> Binding<Bool> {
        Binding(
            get: { active?.stick(which).invertX ?? false },
            set: { val in mutateProfile { p in var s = p.stick(which); s.invertX = val; p.setStick(s, for: which) } }
        )
    }

    private func stickInvertYBinding(_ which: ConsoleStick) -> Binding<Bool> {
        Binding(
            get: { active?.stick(which).invertY ?? false },
            set: { val in mutateProfile { p in var s = p.stick(which); s.invertY = val; p.setStick(s, for: which) } }
        )
    }

    private func stickDeadZoneBinding(_ which: ConsoleStick) -> Binding<Int> {
        Binding(
            get: { Int(((active?.stick(which).deadZone ?? 0) * 100).rounded()) },
            set: { pct in
                mutateProfile { p in
                    var s = p.stick(which)
                    s.deadZone = Float(max(0, min(50, pct))) / 100
                    p.setStick(s, for: which)
                }
            }
        )
    }

    private func stickSensitivityBinding(_ which: ConsoleStick) -> Binding<Int> {
        Binding(
            get: { Int(((active?.stick(which).sensitivity ?? 1) * 100).rounded()) },
            set: { pct in
                mutateProfile { p in
                    var s = p.stick(which)
                    s.sensitivity = Float(max(50, min(200, pct))) / 100
                    p.setStick(s, for: which)
                }
            }
        )
    }

    private func stickSubScreen(_ which: ConsoleStick) -> some View {
        let stick = active?.stick(which) ?? StickMapping()
        let dzPct = Int((stick.deadZone * 100).rounded())
        let sensPct = Int((stick.sensitivity * 100).rounded())
        return ScrollViewReader { scroll in
            List {
                Section {
                    Picker("Acts as", selection: stickTargetBinding(which)) {
                        ForEach(StickTarget.allCases) { target in
                            Text(target.title.localized).tag(target)
                        }
                    }
                    .listRowBackground(pad.isConnected && subFocus == .role ? Theme.brand.opacity(0.16) : nil)
                    .id(SubRow.role.id)

                    if system == .n64 && which == .right {
                        Button("Use for C buttons") {
                            mutateProfile { $0.applyN64CButtonsToRightStick() }
                        }
                        .listRowBackground(pad.isConnected && subFocus == .n64Preset ? Theme.brand.opacity(0.16) : nil)
                        .id(SubRow.n64Preset.id)
                    }
                }

                if stick.target == .buttons {
                    Section("Directions") {
                        ForEach(StickDirection.allCases) { dir in
                            Picker("\(dir.title.localized) \(dir.arrow)", selection: stickDirectionBinding(which, dir)) {
                                Text("Nothing").tag(-1)
                                ForEach(system.padButtons, id: \.button) { entry in
                                    Text(entry.name.localized).tag(Int(entry.button.rawValue))
                                }
                            }
                            .listRowBackground(pad.isConnected && subFocus == .direction(dir) ? Theme.brand.opacity(0.16) : nil)
                            .id(SubRow.direction(dir).id)
                        }
                    }
                }

                Section("Tuning") {
                    Toggle("Invert X axis", isOn: stickInvertXBinding(which))
                        .listRowBackground(pad.isConnected && subFocus == .invertX ? Theme.brand.opacity(0.16) : nil)
                        .id(SubRow.invertX.id)

                    Toggle("Invert Y axis", isOn: stickInvertYBinding(which))
                        .listRowBackground(pad.isConnected && subFocus == .invertY ? Theme.brand.opacity(0.16) : nil)
                        .id(SubRow.invertY.id)

                    Stepper(value: stickDeadZoneBinding(which), in: 0...50, step: 5) {
                        HStack {
                            Text("Dead zone")
                            Spacer()
                            Text("\(dzPct)%").foregroundStyle(.secondary)
                        }
                    }
                    .listRowBackground(pad.isConnected && subFocus == .deadZone ? Theme.brand.opacity(0.16) : nil)
                    .id(SubRow.deadZone.id)

                    Stepper(value: stickSensitivityBinding(which), in: 50...200, step: 10) {
                        HStack {
                            Text("Sensitivity")
                            Spacer()
                            Text("\(sensPct)%").foregroundStyle(.secondary)
                        }
                    }
                    .listRowBackground(pad.isConnected && subFocus == .sensitivity ? Theme.brand.opacity(0.16) : nil)
                    .id(SubRow.sensitivity.id)
                }
            }
            .onChange(of: subFocus) { _, row in
                if pad.isConnected { withAnimation { scroll.scrollTo(row.id, anchor: .center) } }
            }
        }
        .navigationTitle(which.title.localized)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func dpadTargetBinding() -> Binding<DPadTarget> {
        Binding(
            get: { active?.dpad.target ?? .dpad },
            set: { val in mutateProfile { $0.dpad.target = val } }
        )
    }

    private func dpadDirectionBinding(_ dir: StickDirection) -> Binding<Int> {
        Binding(
            get: { active?.dpad.button(for: dir).map { Int($0.rawValue) } ?? -1 },
            set: { raw in mutateProfile { $0.dpad.setButton(raw < 0 ? nil : RetroPad(rawValue: UInt32(raw)), for: dir) } }
        )
    }

    private func dpadSubScreen() -> some View {
        let dpad = active?.dpad ?? DPadMapping()
        return ScrollViewReader { scroll in
            List {
                Section {
                    Picker("Acts as", selection: dpadTargetBinding()) {
                        ForEach(DPadTarget.allCases) { target in
                            Text(target.title.localized).tag(target)
                        }
                    }
                    .listRowBackground(pad.isConnected && subFocus == .role ? Theme.brand.opacity(0.16) : nil)
                    .id(SubRow.role.id)
                }
                if dpad.target == .buttons {
                    Section("Directions") {
                        ForEach(StickDirection.allCases) { dir in
                            Picker("\(dir.title.localized) \(dir.arrow)", selection: dpadDirectionBinding(dir)) {
                                Text("Nothing").tag(-1)
                                ForEach(system.padButtons, id: \.button) { entry in
                                    Text(entry.name.localized).tag(Int(entry.button.rawValue))
                                }
                            }
                            .listRowBackground(pad.isConnected && subFocus == .direction(dir) ? Theme.brand.opacity(0.16) : nil)
                            .id(SubRow.direction(dir).id)
                        }
                    }
                }
            }
            .onChange(of: subFocus) { _, row in
                if pad.isConnected { withAnimation { scroll.scrollTo(row.id, anchor: .center) } }
            }
        }
        .navigationTitle("D-pad")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: Choices

    private func choices(_ row: Row) -> [Choice] {
        switch row {
        case .profile:
            let profiles = mappings.profiles(for: system)
            var list: [Choice]
            if pro.isPro {
                let console = mappings.defaultProfile(for: system)?.name ?? "Standard layout".localized
                list = [Choice(id: "", title: String(format: "Console default (%@)".localized, console))]
            } else {
                list = [Choice(id: "", title: "Standard layout", detail: "Buttons by position")]
            }
            list += profiles.map { Choice(id: $0.id.uuidString, title: $0.name) }
            list.append(Choice(id: "new", title: "New profile", pro: needsProForNewProfile))
            return list
        case .menuTrigger:
            let available = pad.isConnected ? MenuTriggerButton.available(on: pad.boundExtendedGamepad) : Set(MenuTriggerButton.allCases)
            var list: [Choice] = []
            if active != nil {
                list.append(Choice(id: "", title: String(format: "Use default (%@)".localized, globalTrigger.title.localized)))
            }
            list += MenuTrigger.allCases.map { option in
                let missing = pad.boundExtendedGamepad != nil && !option.buttons.isSubset(of: available)
                return Choice(id: option.rawValue, title: option.title,
                              detail: missing ? "This controller doesn't have it, so Hold Menu is used." : option.summary)
            }
            return list
        case .rewindShortcut:
            return RewindShortcut.choices(for: system).map { option in
                let works = option == .off || option.resolved(system: system, profile: active, menu: trigger, buttons: padButtons) != nil
                return Choice(id: option.rawValue, title: option.title,
                              detail: works ? option.summary : rewindUnavailableReason(option),
                              disabled: option.collides(with: trigger))
            }
        default:
            return []
        }
    }

    private func selected(_ row: Row) -> String {
        switch row {
        case .profile:
            if pro.isPro { return mappings.choice(for: game)?.id.uuidString ?? "" }
            return mappings.defaultProfile(for: system)?.id.uuidString ?? ""
        case .menuTrigger:
            if let active { return active.menuTrigger?.rawValue ?? "" }
            return globalTrigger.rawValue
        case .rewindShortcut:
            return rewindChoice.rawValue
        default:
            return ""
        }
    }

    private func open(_ row: Row) {
        focus = row
        let options = choices(row)
        optionFocus = options.first { $0.id == selected(row) }?.id ?? options.first?.id ?? ""
        picker = row
    }

    private func choose(_ id: String, for row: Row) {
        switch row {
        case .profile:
            if id == "new" { addProfile(); return }
            let profile = mappings.profile(UUID(uuidString: id))
            if pro.isPro { mappings.setChoice(profile, for: game) } else { mappings.setDefault(profile, for: system) }
        case .menuTrigger:
            if var profile = active {
                profile.menuTrigger = MenuTrigger(rawValue: id)
                mappings.update(profile)
            } else if let choice = MenuTrigger(rawValue: id) {
                globalTrigger = choice
                // The menu wins a shared button: rewind goes back to the triggers, which no menu choice uses.
                if globalRewind.collides(with: choice) { globalRewind = .triggers }
                if ps2Rewind.collides(with: choice) { ps2Rewind = .off }
            }
        case .rewindShortcut:
            guard let choice = RewindShortcut(rawValue: id), RewindShortcut.choices(for: system).contains(choice),
                  !choice.collides(with: trigger) else { return }
            rewindChoice = choice
        default:
            break
        }
    }

    private func choiceList(_ row: Row) -> some View {
        ScrollViewReader { scroll in
            List(choices(row)) { option in
                Button {
                    guard !option.disabled else { return }
                    choose(option.id, for: row)
                    picker = nil
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.title.localized)
                            if let detail = option.detail { Text(detail.localized).font(.footnote).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if option.pro && !pro.isPro { ProBadge().accessibilityLabel(Text("Texel Pro")) }
                        if option.id == selected(row) { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(option.disabled ? 0.45 : 1)
                .id(option.id)
                .listRowBackground(pad.isConnected && option.id == optionFocus ? Theme.brand.opacity(0.16) : nil)
                .accessibilityAddTraits(option.id == selected(row) ? .isSelected : [])
            }
            .onChange(of: optionFocus, initial: true) { _, id in
                if pad.isConnected { scroll.scrollTo(id, anchor: .center) }
            }
        }
        .navigationTitle(row == .profile ? "Profile".localized
                         : row == .rewindShortcut ? "Rewind with".localized : "Open the game menu with".localized)
    }

    // MARK: Profiles

    /// A new profile, starting from the one in use. Unlimited profiles are part of Pro; one per console is free.
    @discardableResult
    private func addProfile() -> MappingProfile? {
        guard !needsProForNewProfile else {
            paywallFeature = .mapping
            return nil
        }
        let count = mappings.profiles(for: system).count
        let name = count == 0 ? String(format: "My %@ layout".localized, system.name) : String(format: "Layout %lld".localized, count + 1)
        let profile = mappings.add(name: name, system: system, copying: active)
        // The console's first profile becomes its default; with Pro, a later one is this game's own.
        if pro.isPro && count > 0 { mappings.setChoice(profile, for: game) }
        return mappings.profile(profile.id)
    }

    /// The profile a remap changes: the one in use, else a new one, else (free, with one profile not in use) that one.
    private func editableProfile() -> MappingProfile? {
        if let active { return active }
        if !needsProForNewProfile { return addProfile() }
        guard let existing = mappings.profiles(for: system).first else { return nil }
        mappings.setDefault(existing, for: system)
        return existing
    }

    private func mutateProfile(_ edit: (inout MappingProfile) -> Void) {
        guard var profile = editableProfile() else { return }
        edit(&profile)
        mappings.update(profile)
    }

    private func reset(_ profile: MappingProfile) {
        var copy = profile
        copy.resetToStandard()
        mappings.update(copy)
    }

    // MARK: Press or move to assign

    private func startCapture(_ button: RetroPad) {
        focus = .button(button)
        capturing = button
        captureTimeout?.cancel()
        pad.onCaptureControl = { control in assignControl(control, to: button) }
        captureTimeout = Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { stopCapture() }
        }
    }

    private func stopCapture() {
        captureTimeout?.cancel()
        captureTimeout = nil
        pad.onCaptureSource = nil
        pad.onCaptureControl = nil
        capturing = nil
    }

    private func assignControl(_ control: CapturedControl, to button: RetroPad) {
        stopCapture()
        mutateProfile { $0.captureControl(control, for: button) }
    }

    private func captureCard(_ button: RetroPad) -> some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea().onTapGesture { stopCapture() }
            VStack(spacing: 14) {
                Image(systemName: "gamecontroller.fill").font(.system(size: 30)).foregroundStyle(Theme.v)
                Text(verbatim: String(format: "Press a button or move a stick for %@".localized, system.padButtonName(button).localized))
                    .font(Theme.display(17, weight: .semibold))
                    .multilineTextAlignment(.center)
                Text("Or choose it here:").font(.footnote).foregroundStyle(.secondary)
                // Touch fallback: the same choice without pressing.
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                        ForEach(PadSource.allCases) { source in
                            Button(source.title.localized) { assignControl(.button(source), to: button) }
                                .buttonStyle(.bordered)
                                .font(.footnote)
                                .accessibilityIdentifier("controllerButtons.capture.\(source.rawValue)")
                        }
                        ForEach(StickDirection.allCases) { dir in
                            Button(CapturedControl.rightStick(dir).title) { assignControl(.rightStick(dir), to: button) }
                                .buttonStyle(.bordered)
                                .font(.footnote)
                        }
                        ForEach(StickDirection.allCases) { dir in
                            Button(CapturedControl.leftStick(dir).title) { assignControl(.leftStick(dir), to: button) }
                                .buttonStyle(.bordered)
                                .font(.footnote)
                        }
                    }
                }
                .frame(maxHeight: 240)
                Button("Cancel", role: .cancel) { stopCapture() }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(Theme.onAccent) // dark text on the mint fill (4.5:1; white was 1.6:1)
            }
            .padding(20)
            .frame(maxWidth: 420)
            .glassCard(cornerRadius: 22)
            .padding(20)
        }
        .accessibilityIdentifier("controllerButtons.capture")
    }

    // MARK: Controller

    private func handle(_ command: PadCommand) {
        // The 3D guide and the shortcut card take the controller while they are up.
        if showGuide || capturingHotkey != nil { return }
        if paywallFeature != nil {
            if command == .back { paywallFeature = nil }
            return
        }
        if let picker {
            let ids = choices(picker).map(\.id)
            guard let index = ids.firstIndex(of: optionFocus) else { self.picker = nil; return }
            switch command {
            case .up, .left: optionFocus = ids[max(0, index - 1)]
            case .down, .right: optionFocus = ids[min(index + 1, ids.count - 1)]
            case .confirm:
                if choices(picker).first(where: { $0.id == optionFocus })?.disabled == true { return }
                choose(optionFocus, for: picker); self.picker = nil
            case .back: self.picker = nil
            default: break
            }
            return
        }
        if let screen = subScreen {
            handleSubScreen(command, screen: screen)
            return
        }
        let rows = rows
        guard let index = rows.firstIndex(of: focus) else { focus = .profile; return }
        switch command {
        case .up: focus = rows[max(0, index - 1)]
        case .down: focus = rows[min(index + 1, rows.count - 1)]
        case .back: dismiss()
        case .confirm:
            switch focus {
            case .guide: showGuide = true
            case .hotkey(let action): capturingHotkey = action
            case .profile, .menuTrigger, .rewindShortcut: open(focus)
            case .leftStick: openSubScreen(.stick(.left))
            case .rightStick: openSubScreen(.stick(.right))
            case .dpad: openSubScreen(.dpad)
            case .swapSticks: mutateProfile { $0.toggleSwapSticks() }
            case .analogTriggers: mutateProfile { $0.analogTriggers.toggle() }
            case .button(let button): startCapture(button)
            case .reset: if let active { reset(active) }
            }
        case .left, .right:
            let delta = command == .right ? 1 : -1
            switch focus {
            case .profile, .menuTrigger, .rewindShortcut:
                let ids = choices(focus).filter { (!$0.pro || pro.isPro) && !$0.disabled }.map(\.id).filter { $0 != "new" }
                if let at = ids.firstIndex(of: selected(focus)) {
                    choose(ids[min(max(at + delta, 0), ids.count - 1)], for: focus)
                }
            case .swapSticks:
                mutateProfile { $0.toggleSwapSticks() }
            case .analogTriggers:
                mutateProfile { $0.analogTriggers.toggle() }
            case .hotkey(let action):
                // Left or right turns a shortcut off without touching the screen.
                if active?.hotkey(for: action) != nil { mutateProfile { $0.setHotkey(nil, for: action) } }
            default:
                break
            }
        default: break
        }
    }

    private func handleSubScreen(_ command: PadCommand, screen: SubScreen) {
        let list = subRows(for: screen)
        guard let index = list.firstIndex(of: subFocus) else { subFocus = .role; return }
        switch command {
        case .up: subFocus = list[max(0, index - 1)]
        case .down: subFocus = list[min(index + 1, list.count - 1)]
        case .back: subScreen = nil
        case .left, .right, .confirm:
            let delta = command == .left ? -1 : 1
            switch screen {
            case .stick(let which):
                switch subFocus {
                case .role:
                    let all = StickTarget.allCases
                    let cur = active?.stick(which).target ?? .standard
                    let idx = all.firstIndex(of: cur) ?? 0
                    let next = all[(idx + delta + all.count) % all.count]
                    mutateProfile { p in var s = p.stick(which); s.target = next; p.setStick(s, for: which) }
                case .n64Preset:
                    mutateProfile { $0.applyN64CButtonsToRightStick() }
                case .direction(let dir):
                    let options: [RetroPad?] = [nil] + system.padButtons.map(\.button)
                    let cur = active?.stick(which).button(for: dir)
                    let idx = options.firstIndex(where: { $0 == cur }) ?? 0
                    let next = options[(idx + delta + options.count) % options.count]
                    mutateProfile { p in var s = p.stick(which); s.setButton(next, for: dir); p.setStick(s, for: which) }
                case .invertX:
                    mutateProfile { p in var s = p.stick(which); s.invertX.toggle(); p.setStick(s, for: which) }
                case .invertY:
                    mutateProfile { p in var s = p.stick(which); s.invertY.toggle(); p.setStick(s, for: which) }
                case .deadZone:
                    mutateProfile { p in
                        var s = p.stick(which)
                        let pct = Int((s.deadZone * 100).rounded()) + (delta * 5)
                        s.deadZone = Float(max(0, min(50, pct))) / 100
                        p.setStick(s, for: which)
                    }
                case .sensitivity:
                    mutateProfile { p in
                        var s = p.stick(which)
                        let pct = Int((s.sensitivity * 100).rounded()) + (delta * 10)
                        s.sensitivity = Float(max(50, min(200, pct))) / 100
                        p.setStick(s, for: which)
                    }
                }
            case .dpad:
                switch subFocus {
                case .role:
                    let all = DPadTarget.allCases
                    let cur = active?.dpad.target ?? .dpad
                    let idx = all.firstIndex(of: cur) ?? 0
                    let next = all[(idx + delta + all.count) % all.count]
                    mutateProfile { $0.dpad.target = next }
                case .direction(let dir):
                    let options: [RetroPad?] = [nil] + system.padButtons.map(\.button)
                    let cur = active?.dpad.button(for: dir)
                    let idx = options.firstIndex(where: { $0 == cur }) ?? 0
                    let next = options[(idx + delta + options.count) % options.count]
                    mutateProfile { $0.dpad.setButton(next, for: dir) }
                default:
                    break
                }
            }
        default: break
        }
    }
}
