import LinkPresentation
import SwiftUI

/// The 3D controllers with the line under them that says what the held (or chosen) button does.
struct ControllerGuide3D: View {
    let profile: MappingProfile
    @Binding var selection: GuideSource?
    var onClose: (() -> Void)? = nil
    /// Draws this modern controller instead of the connected one (the debug model gallery).
    var forcedKind: ModernControllerKind? = nil
    /// Fills the screen edge to edge, with the text in a panel at the bottom. Otherwise it is a card (the editor's tab).
    var fullScreen = false
    /// Draws the Saturn's 3D Control Pad instead of its Control Pad (the game is set to use it).
    var saturn3DPad = false
    /// The Wii controller the game is played with (Game settings): its model is drawn and its buttons are named.
    var wii = WiiController.nunchuk
    /// Lets the player change that Wii controller from the guide; nil hides the choice (the editor's tab, the gallery).
    var onWiiChange: ((WiiController) -> Void)? = nil
    /// A control at the top of the full-screen bottom stack (the game's "Save for this game"). Hidden during a choice.
    var accessory: AnyView? = nil
    /// Changes the profile and saves it.
    let edit: (_ change: (inout MappingProfile) -> Void) -> Void

    @Environment(ControllerManager.self) private var pad
    @Environment(ProStore.self) private var pro
    @Environment(\.verticalSizeClass) private var verticalSize
    /// Sideways on a phone the how-to card shows only its headline until it is tapped.
    @State private var railTipOpen = Self.debugTipOpen
    /// The sideways column is scrolled away from its top or bottom: what is cut off there fades out.
    @State private var railFadesTop = false
    @State private var railFadesBottom = false
    @State private var state: ControllerGuideState = {
        let state = ControllerGuideState()
        #if DEBUG
        if let focus = TestHooks.focus { state.focus = focus }
        #endif
        return state
    }()
    @State private var showPaywall = false
    @State private var tuning: StickSide? = Self.debugTuning
    @State private var card: SharedCard?
    @State private var showShortcuts = Self.debugShortcuts
    /// The Controller model list as the controller drives it (holding the confirm button opens it).
    @State private var padMenu: PadOptionsMenu?
    @AppStorage(MenuTrigger.preferenceKey) private var globalTrigger = MenuTrigger.menuButton
    /// The full-screen guide's how-to panel, closed with its ✕. It stays closed; what a press does still shows.
    @AppStorage("guide.tipClosed") private var tipClosed = false
    /// The first-run demo has played.
    @AppStorage("guide.demoSeen") private var demoSeen = false

    var body: some View {
        Group {
            if fullScreen {
                // The scene fills the whole screen, under the status area too; the panel floats over its bottom. The
                // reader passes on how much the bars and panel cover, so labels stay out from under them.
                // This reader stays inside the safe area, so it knows what the bars and the status area cover; what it
                // holds then spreads under them.
                GeometryReader { proxy in
                    let insets = proxy.safeAreaInsets
                    let fullWidth = proxy.size.width + insets.leading + insets.trailing
                    // A phone held sideways is too short for the controls to sit under the controllers: they stand in
                    // a column at the trailing side. The scene stops short of the column, with as much room past its
                    // free width as the status area takes at the other side, so the controllers sit (and turn) in the
                    // middle of what is left.
                    let railWidth: CGFloat = sideways ? min(260, max(228, proxy.size.width * 0.27)) : 0
                    let sceneWidth: CGFloat? = sideways ? max(1, fullWidth - insets.trailing - railWidth - 10 + insets.leading) : nil
                    ZStack(alignment: .topLeading) {
                        sceneView(chrome: EdgeInsets(top: insets.top, leading: insets.leading, bottom: insets.bottom,
                                                     trailing: sideways ? insets.leading : insets.trailing))
                            .frame(width: sceneWidth)
                            // Sideways the second controller can reach past the scene's edge beside the column: it fades out
                            // there instead of ending in a straight line (Hernan, iPhone 18 Pro, 19 Dec 2026).
                            .mask { if sideways { Self.trailingFade } else { Color.black } }
                        if sideways {
                            rail(height: proxy.size.height)
                                .frame(width: railWidth)
                                .padding(EdgeInsets(top: insets.top, leading: 0, bottom: insets.bottom, trailing: insets.trailing))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        }
                    }
                    .ignoresSafeArea()
                }
                .background(AuroraBackground().ignoresSafeArea())
                    .safeAreaInset(edge: .bottom) {
                        if !sideways {
                        VStack(spacing: 8) {
                            if let accessory, state.pick == nil { accessory }
                            pickChip()
                            if state.players.count > 1 { playerPicker }
                            if state.pick == nil {
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: 8) { menuButton; shortcutsButton; if offersLetters { lettersButton } }
                                    VStack(spacing: 8) {
                                        HStack(spacing: 8) { menuButton; shortcutsButton }
                                        if offersLetters { lettersButton }
                                    }
                                }
                            }
                            if state.modelKey != nil || offersWiiChoice {
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: 8) { focusPicker; wiiMenu; modelMenu }
                                    VStack(spacing: 8) { focusPicker; HStack(spacing: 8) { wiiMenu; modelMenu } }
                                    VStack(spacing: 8) { focusPicker; wiiMenu; modelMenu }
                                }
                            } else {
                                focusPicker
                            }
                            if showsPanel { panel.transition(.move(edge: .bottom).combined(with: .opacity)) }
                        }
                        .padding(.bottom, showsPanel ? 0 : 8)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { state.bottomBarFrame = $0 }
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: showsPanel)
                    // Sideways nothing sits under the controllers, so labels may use the whole height.
                    .onChange(of: sideways, initial: true) { _, on in if on { state.bottomBarFrame = nil } }
            } else if sideways {
                // The editor's 3D tab on a phone held sideways: the controllers at the leading side, the words beside them.
                HStack(spacing: 10) {
                    scene
                        .background(AuroraBackground().opacity(0.6))
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    VStack(spacing: 8) {
                        focusPicker
                        modelMenu
                        Spacer(minLength: 0)
                        pickChip(stacked: true)
                        caption
                    }
                    .frame(width: 228)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            } else {
                VStack(spacing: 10) {
                    scene
                        .background(AuroraBackground().opacity(0.6))
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .padding(.horizontal, 12)
                    pickChip()
                    caption
                        .padding(.horizontal, 20)
                        .padding(.bottom, 12)
                }
            }
        }
        // While the guide is open, controller presses light it up instead of moving around the menus.
        // Holding the confirm button opens the Controller model list, as holding it opens an item's options elsewhere.
        .onAppear { pad.push("controller-guide", capturesMenu: onClose != nil, holdsConfirm: true) { command in
            if command == .menu { onClose?() }
            if command == .options { showPadModelMenu() }
        } }
        .onDisappear { pad.pop("controller-guide") }
        .onChange(of: forcedKind, initial: true) { _, kind in
            state.forcedKind = kind
            if let kind { state.kind = kind; state.capabilities = ControllerCapabilities() }
        }
        .padOptions($padMenu)
        .sheet(isPresented: $showPaywall) { PaywallView(highlight: .mapping) }
        .sheet(item: Binding(get: { tuning.map(TunedStick.init) }, set: { tuning = $0?.side })) { item in
            StickTunerView(side: item.side, kind: state.kind, tuning: profile.guideStickMapping(item.side), live: state) { tuned in
                edit { $0.guideSetStickMapping(tuned, for: item.side) }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showShortcuts) {
            // Full height: the card for choosing a shortcut lists every button.
            HotkeySheet(profile: profile, kind: state.kind, edit: edit)
                .presentationDetents([.large])
        }
        .sheet(item: $card) { card in
            ShareSheet(items: [CardItem(image: card.image,
                                        title: String(format: "%@ on %@".localized, system.name, state.kind.title.localized))])
        }
        .toolbar {
            if fullScreen {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        if let image = state.makeCard?() {
                            card = SharedCard(image: image)
                            #if DEBUG
                            // Lets a test read the card back from the app's container.
                            try? image.pngData()?.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("guide-card.png"))
                            #endif
                        }
                    } label: { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel("Share layout")
                }
            }
        }
        .onAppear {
            // First visit: a few seconds of a finger showing how editing works.
            #if DEBUG
            if let source = TestHooks.pick { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { state.pick = .button(source) } }
            #endif
            guard fullScreen, !demoSeen else { return }
            demoSeen = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { state.perform?(.demo) }
        }
    }

    /// Wraps the stick side so the tuner sheet can be presented by item.
    private struct TunedStick: Identifiable {
        let side: StickSide
        var id: String { side == .left ? "left" : "right" }
    }

    private var system: GameSystem { profile.system }

    private var drawsSaturn3DPad: Bool {
        #if DEBUG
        if TestHooks.saturn3DPad { return true }
        #endif
        return saturn3DPad
    }

    private var drawnWii: WiiController {
        #if DEBUG
        if let forced = TestHooks.wii { return forced }
        #endif
        return system == .wii ? wii : .nunchuk
    }

    /// What opens Texel's menu with this profile: its own choice, or the one in Settings.
    private var trigger: MenuTrigger { profile.menuTrigger(global: globalTrigger) }

    private var scene: some View { sceneView(chrome: EdgeInsets()) }

    /// A phone held sideways: little height, so the controls stand beside the controllers instead of under them.
    private var sideways: Bool { verticalSize == .compact }

    /// The full-screen guide's controls as a column, for a phone held sideways. `height` is the room it has; taller
    /// content (the open how-to card with every button showing) scrolls.
    private func rail(height: CGFloat) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 8) {
                focusPicker
                wiiMenu
                modelMenu
                if state.players.count > 1 {
                    ViewThatFits(in: .horizontal) {
                        playerPicker
                        ScrollView(.horizontal, showsIndicators: false) { playerPicker }
                    }
                }
                if state.pick == nil {
                    if let accessory { accessory.padding(.horizontal, -16) }
                    menuButton
                    shortcutsButton
                    if offersLetters { lettersButton }
                }
                Spacer(minLength: 0)
                pickChip(stacked: true)
                if showsPanel { railPanel.transition(.opacity) }
            }
            .frame(maxWidth: .infinity, minHeight: max(0, height - 12))
            .padding(.vertical, 6)
        }
        .scrollBounceBehavior(.basedOnSize)
        // When the open how-to card makes the column taller than the screen, it is the card that stays in view.
        .defaultScrollAnchor(.bottom)
        // A taller column used to slide under the bar's buttons and end in a straight, darker box there (Hernan,
        // iPhone 18 Pro, 24 Dec 2026). The system's own edge effect is off, and what scrolls out fades instead.
        .withoutScrollEdgeEffect()
        .onScrollGeometryChange(for: [Bool].self) { geometry in
            let above = geometry.contentOffset.y + geometry.contentInsets.top
            let below = geometry.contentSize.height + geometry.contentInsets.bottom - geometry.contentOffset.y - geometry.containerSize.height
            return [above > 2, below > 2]
        } action: { _, hidden in
            withAnimation(.easeOut(duration: 0.15)) { railFadesTop = hidden[0]; railFadesBottom = hidden[1] }
        }
        .mask { Self.railFade(top: railFadesTop, bottom: railFadesBottom) }
        .animation(.easeOut(duration: 0.2), value: showsPanel)
    }

    /// The column's mask: solid, with a soft fade over its first and last 30 points where more is scrolled out of view.
    private static func railFade(top: Bool, bottom: Bool) -> some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(top ? 0 : 1), .black], startPoint: .top, endPoint: .bottom).frame(height: 30)
            Color.black
            LinearGradient(colors: [.black, .black.opacity(bottom ? 0 : 1)], startPoint: .top, endPoint: .bottom).frame(height: 30)
        }
    }

    /// The how-to card in the column: the headline alone, and the hint under it once tapped.
    private var railPanel: some View {
        let open = railTipOpen && !tipClosed
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(headline).font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                    .contentTransition(.opacity)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !tipClosed {
                    Image(systemName: "chevron.up")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(open ? 180 : 0))
                        .accessibilityHidden(true)
                }
            }
            if open {
                Text(hint).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack {
                    Button { state.perform?(.demo) } label: {
                        Image(systemName: "hand.tap")
                            .font(.system(size: 12, weight: .bold))
                            .frame(width: 28, height: 28)
                            .background(.white.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show me how")
                    Spacer()
                    Button { tipClosed = true } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .frame(width: 28, height: 28)
                            .background(.white.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close tips")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onTapGesture { if !tipClosed { withAnimation(.easeOut(duration: 0.2)) { railTipOpen.toggle() } } }
        .accessibilityAddTraits(tipClosed ? [] : .isButton)
        .animation(.easeOut(duration: 0.12), value: headline)
    }

    /// The scene's mask beside the column: solid, then a soft fade over its last 72 points (mirrored in right-to-left).
    private static var trailingFade: some View {
        HStack(spacing: 0) {
            Color.black
            LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .leading, endPoint: .trailing)
                .flipsForRightToLeftLayoutDirection(true)
                .frame(width: 72)
        }
    }

    private func sceneView(chrome: EdgeInsets) -> some View {
        // Anyone can look and press; reassigning a button on the 3D controllers is part of Pro.
        // Anyone can start a choice and see what glows; saving it is part of Pro.
        MappingSceneView(profile: profile, selection: $selection, state: state, chrome: chrome, canEdit: pro.isPro,
                         onLocked: { showPaywall = true },
                         saturn3DPad: drawsSaturn3DPad,
                         wii: drawnWii,
                         menuTrigger: trigger,
                         turbo: HoldButtons.turbo.mask(for: system),
                         // Turbo is the console's own setting (Game settings › Turbo buttons), shared by every profile.
                         onTurbo: { button, on in HoldButtons.turbo.set(button, holds: on, on: system) },
                         onTune: { side in if pro.isPro { tuning = side } else { showPaywall = true } },
                         onStick: { side, stick in edit { $0.guideSetStick(side, moves: stick) } },
                         sideways: sideways,
                         onAssign: { source, button, shown in edit { $0.guideAssign(source, to: button, among: shown) } })
        .accessibilityLabel("3D view of the \(profile.system.name) controller and your controller")
        .overlay(alignment: .topTrailing) {
            if !fullScreen && !sideways {
                VStack(alignment: .trailing, spacing: 8) { focusPicker; modelMenu }.padding(12)
            }
        }
    }

    /// While choosing: what to tap next, plus Nothing, Its click and Cancel. After a change: what changed, for a moment.
    /// `stacked`: for a narrow column, the words above and the buttons under them.
    @ViewBuilder private func pickChip(stacked: Bool = false) -> some View {
        if let pick = state.pick {
            Group {
                if stacked {
                    pickStack(pick)
                } else {
                    // One row while the buttons fit beside the words. A stick's click has four of them (Nothing,
                    // Shortcuts, Tune, Cancel), which on a phone held upright squeezed every word into a column of
                    // letters; then the words go above and the buttons under them.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            pickWords(pick, lines: 2).frame(idealWidth: 170, alignment: .leading)
                            Spacer(minLength: 6)
                            HStack(spacing: 8) { pickButtons(pick) }.fixedSize()
                        }
                        .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 8)
                        pickStack(pick)
                    }
                    .frame(maxWidth: 560)
                }
            }
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.v.opacity(0.6), lineWidth: 1))
            .padding(.horizontal, stacked ? 0 : 16)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        } else if let note = state.pickNote {
            Label(note, systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(.ultraThinMaterial, in: Capsule())
                .transition(.opacity)
        }
    }

    /// The words above and the buttons under them, in one row or, when that is too wide, two by two.
    private func pickStack(_ pick: GuidePick) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            pickWords(pick, lines: 3)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { pickButtons(pick) }.fixedSize()
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible())], alignment: .leading, spacing: 6) {
                    pickButtons(pick)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
    }

    private func pickWords(_ pick: GuidePick, lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(pickTitle(pick)).font(.subheadline.weight(.semibold)).lineLimit(lines)
            HStack(spacing: 10) {
                legend(Color(MappingSceneView.Coordinator.currentColor), "Now")
                legend(Theme.v, "Can choose")
            }
            if !pro.isPro { Text("Saving changes is part of Texel Pro").font(.caption).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private func pickButtons(_ pick: GuidePick) -> some View {
        if case .button = pick { chipButton("Nothing", .nothing) }
        if case .button(let source) = pick, let button = HotkeyButton(source) {
            // A stick tapped on a console with no stick to move opens as its click: its directions are offered there too.
            if source == .l3 || source == .r3 {
                stickShortcutMenu(source == .l3 ? .left : .right, click: button)
            } else {
                shortcutMenu(button)
            }
        }
        if case .stick(let side) = pick { stickShortcutMenu(side, click: nil) }
        if offersClick(pick) { chipButton("Its click", .useClick) }
        if offersTune(pick) { chipButton("Tune", .tune) }
        chipButton("Cancel", .cancel)
    }

    /// Save state or Load state straight on the button being chosen (a d-pad arm too), without opening Shortcuts: where
    /// the owner looked for them (24 Dec 2026). The one already on this button carries a tick; choosing it takes it off.
    private func shortcutMenu(_ button: HotkeyButton) -> some View {
        Menu { shortcutItems(button) } label: { Label("Shortcuts".localized, systemImage: "bolt.circle") }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .accessibilityIdentifier("guide.pick.shortcut")
    }

    private func shortcutItems(_ button: HotkeyButton) -> some View {
        ForEach(HotkeyAction.allCases) { action in
            let on = profile.hotkeyAction(pressing: button) == action
            Button { setShortcut(action, on: button, off: on) } label: {
                Label(action.title.localized, systemImage: on ? "checkmark" : action.symbol)
            }
            .accessibilityIdentifier("guide.pick.shortcut.\(button.rawValue).\(action.rawValue)")
        }
    }

    /// The same for a stick: pressing it in (`click`, when the choice is the stick's click) and each direction, pushed
    /// firmly, can save or load. The owner asked for it on a DS game, whose right stick does nothing (24 Dec 2026).
    /// Each direction shows the shortcut it holds.
    private func stickShortcutMenu(_ side: StickSide, click: HotkeyButton?) -> some View {
        let held = profile.stickHotkeys(side)
        return Menu {
            if let click {
                Section((side == .left ? "Left stick button" : "Right stick button").localized) { shortcutItems(click) }
            }
            Section((side == .left ? "Your left stick" : "Your right stick").localized) {
                ForEach(StickDirection.allCases) { direction in
                    Menu { shortcutItems(HotkeyButton(side, direction)) } label: {
                        let title = direction.arrow + " " + direction.title.localized
                        Text(verbatim: held[direction].map { title + " · " + $0.title.localized } ?? title)
                    }
                    .accessibilityIdentifier("guide.pick.stickShortcut.\(direction.rawValue)")
                }
            }
        } label: {
            Label("Shortcuts".localized, systemImage: "bolt.circle")
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .accessibilityIdentifier("guide.pick.shortcut")
    }

    private func setShortcut(_ action: HotkeyAction, on button: HotkeyButton, off: Bool) {
        guard pro.isPro else { showPaywall = true; return }
        edit { $0.setHotkey(off ? nil : HotkeyBinding([button]), for: action) }
        let name = button.direction == nil ? state.kind.label(for: button.guideSource).localized : button.title.localized
        let note: String
        if button.stick != nil {
            note = off ? String(format: "%@ moves the game again".localized, name)
                : String(format: "Shortcut: %@. Push the stick all the way; the game doesn't get this direction.".localized, action.title.localized)
        } else if off {
            note = String(format: "%@ now presses %@".localized, name,
                          system.padButtonName(profile.gameButton(for: button), wii: drawnWii).localized)
        } else {
            note = String(format: "Shortcut: %@. The game doesn't get this button.".localized, action.title.localized)
        }
        withAnimation(.easeOut(duration: 0.2)) { state.perform?(.cancel) }
        state.pickNote = note
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { if state.pickNote == note { state.pickNote = nil } }
    }

    private func legend(_ color: Color, _ title: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title.localized).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
        }
    }

    private func chipButton(_ title: String, _ command: GuidePickCommand) -> some View {
        Button(title.localized) { withAnimation(.easeOut(duration: 0.2)) { state.perform?(command) } }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
    }

    private func pickTitle(_ pick: GuidePick) -> String {
        switch pick {
        case .button(let source):
            String(format: "Choose what %@ presses".localized, state.kind.label(for: source).localized)
        case .stick(let side):
            (side == .left ? "Choose what your left stick moves" : "Choose what your right stick moves").localized
        case .console(let button):
            String(format: "Press or tap the button for %@".localized, MappingSceneView.Coordinator.consoleName(button, system, wii: drawnWii))
        case .consoleStick(let stick):
            String(format: "Move or tap the stick for the %@".localized,
                   (stick == .main ? system.mainStickName(wii: drawnWii) : system.secondStickName).localized)
        }
    }

    /// A stick (chosen to move something or for its click) can be tuned.
    private func offersTune(_ pick: GuidePick) -> Bool {
        switch pick {
        case .stick: true
        case .button(let source): source == .l3 || source == .r3
        default: false
        }
    }

    /// A stick choice can switch to choosing what pressing the stick does.
    private func offersClick(_ pick: GuidePick) -> Bool {
        switch pick {
        case .stick: true
        case .consoleStick(let stick): system.padButtons(wii: drawnWii).contains { $0.button == (stick == .main ? .l3 : .r3) }
        default: false
        }
    }

    /// Frames both controllers, or one of them up close.
    #if DEBUG
    private static var debugTuning: StickSide? { TestHooks.tune }
    private static var debugTipOpen: Bool { TestHooks.tipOpen }
    private static var debugShortcuts: Bool { TestHooks.shortcuts || TestHooks.shortcutCapture != nil }
    #else
    private static var debugTuning: StickSide? { nil }
    private static var debugTipOpen: Bool { false }
    private static var debugShortcuts: Bool { false }
    #endif

    private var focusPicker: some View {
        HStack(spacing: 2) {
            focusButton(.console, system.tag)
            focusButton(.both, "Both".localized)
            focusButton(.modern, "Yours".localized)
        }
        .padding(3)
        .liquidGlassCapsule()
    }

    private var offersWiiChoice: Bool { system == .wii && onWiiChange != nil }

    /// Which Wii controller the guide draws and maps to: the Remote with the Nunchuk, the Remote held sideways or the
    /// Classic Controller. The same choice as Game settings › Wii controller, so the game is played with it too.
    @ViewBuilder private var wiiMenu: some View {
        if offersWiiChoice {
            Menu {
                // A choice under way was for a button of the controller being put away.
                Picker("Wii controller", selection: Binding(get: { drawnWii }, set: { state.perform?(.cancel); onWiiChange?($0) })) {
                    ForEach(WiiController.allCases) { Text($0.title.localized).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 5) {
                    Text(drawnWii.title.localized)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            .liquidGlassCapsule()
            .accessibilityLabel("Wii controller")
            .accessibilityValue(drawnWii.title.localized)
            .accessibilityIdentifier("guide.wiiController")
        }
    }

    /// Which controller is drawn and named: Automatic (what Texel recognised) or the model the player picks, for when it
    /// recognises a controller wrongly. The same choice as Settings › Controller model, kept for this controller.
    @ViewBuilder private var modelMenu: some View {
        if let key = state.modelKey {
            Menu {
                Picker("Controller model", selection: Binding(
                    get: { state.chosenKind?.rawValue ?? "" },
                    set: { ControllerModelChoice.set(ModernControllerKind(rawValue: $0), forKey: key) })) {
                    Text(String(format: "Automatic (%@)".localized, state.detectedKind.modelTitle.localized)).tag("")
                    ForEach(ModernControllerKind.allCases, id: \.self) { Text($0.modelTitle.localized).tag($0.rawValue) }
                }
                // The choices straight in the menu, not in a submenu of it.
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "gamecontroller").font(.caption.weight(.semibold))
                    // Only the model: the controller icon says what it is, and "Controller: Xbox controller" pushed
                    // the row to two lines in French, Italian, Japanese and Arabic, hiding the name tags.
                    Text(state.kind.modelTitle.localized)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            .liquidGlassCapsule()
            .accessibilityLabel("Controller model")
            .accessibilityValue(state.chosenKind == nil
                                ? String(format: "Automatic (%@)".localized, state.detectedKind.modelTitle.localized)
                                : state.kind.modelTitle.localized)
            .accessibilityIdentifier("guide.controllerModel")
        }
    }

    /// The same list for the controller: Automatic, then every model, with the ring on the one in force.
    private func showPadModelMenu() {
        guard let key = state.modelKey, state.pick == nil, padMenu == nil else { return }
        let chosen = state.chosenKind
        let automatic = PadOption(title: String(format: "Automatic (%@)".localized, state.detectedKind.modelTitle.localized),
                                  verbatim: true, current: chosen == nil) { ControllerModelChoice.set(nil, forKey: key) }
        padMenu = PadOptionsMenu(title: "Controller model".localized, options: [automatic] + ModernControllerKind.allCases.map { kind in
            PadOption(title: kind.modelTitle, current: chosen == kind) { ControllerModelChoice.set(kind, forKey: key) }
        })
    }

    /// The players' controllers when more than one is connected: each shows its own model.
    private var playerPicker: some View {
        HStack(spacing: 2) {
            ForEach(state.players, id: \.self) { player in
                Button { state.seat = player.seat } label: {
                    Text(String(format: "P%lld · %@".localized, player.seat + 1, player.kind.title.localized))
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(state.seat == player.seat ? Color.white.opacity(0.2) : .clear, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(state.seat == player.seat ? .isSelected : [])
            }
        }
        .padding(3)
        .liquidGlassCapsule()
    }

    /// Consoles with lettered face buttons, played on a controller with letters: the letters can be matched.
    private var offersLetters: Bool {
        system.hasMatchingLetters(wii: drawnWii) && state.kind.lettersDifferFromNintendo
    }

    /// Match letters (A presses A) instead of positions.
    private var lettersButton: some View {
        let on = profile.lettersMatched
        return Button {
            guard pro.isPro else { showPaywall = true; return }
            edit { $0.setLettersMatched(!on) }
        } label: {
            Label("Match letters", systemImage: on ? "checkmark.circle.fill" : "circle")
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .foregroundStyle(on ? Color.black : .primary)
                .background { if on { Capsule().fill(Theme.v) } }
        }
        .buttonStyle(.plain)
        .liquidGlassCapsule()
        .accessibilityLabel("Match letters")
        .accessibilityValue(on ? "On" : "Off")
    }

    /// Texel's own menu: what opens it with this profile. The same choice as in the list editor and in Settings.
    private var menuButton: some View {
        Menu {
            Picker("Open the game menu with", selection: Binding(
                get: { profile.menuTrigger?.rawValue ?? "" },
                set: { raw in
                    guard pro.isPro else { showPaywall = true; return }
                    edit { $0.menuTrigger = MenuTrigger(rawValue: raw) }
                })) {
                Text(String(format: "Use default (%@)".localized, globalTrigger.title.localized)).tag("")
                ForEach(MenuTrigger.allCases) { Text($0.title.localized).tag($0.rawValue) }
            }
        } label: {
            Label(String(format: "Texel menu · %@".localized, trigger.title.localized), systemImage: "line.3.horizontal.circle")
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
        .liquidGlassCapsule()
        .accessibilityIdentifier("guide.menuTrigger")
    }

    /// Save state and Load state on a controller button: how many are set, and the sheet that sets them.
    private var shortcutsButton: some View {
        let count = profile.hotkeyBindings.count
        return Button { showShortcuts = true } label: {
            Label(count == 0 ? "Shortcuts".localized : String(format: "Shortcuts · %lld".localized, count), systemImage: "bolt.circle")
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
        .liquidGlassCapsule()
        .accessibilityIdentifier("guide.shortcuts")
    }

    private func focusButton(_ focus: GuideFocus, _ title: String) -> some View {
        Button {
            // Tapping the chosen one again resets the view to it.
            if state.focus == focus { state.perform?(.refocus) } else { state.focus = focus }
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(state.focus == focus ? Color.white.opacity(0.2) : .clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(state.focus == focus ? .isSelected : [])
    }

    /// Closed tutorials come back as just the headline while a button is held or chosen.
    private var showsPanel: Bool {
        // While choosing, the chip says what to do; the panel steps aside.
        state.pick == nil && (!tipClosed || state.pressed != nil || state.stickLine != nil || selection != nil)
    }

    private var panel: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 4) {
                Text(headline).font(.headline).multilineTextAlignment(.center)
                    .contentTransition(.opacity)
                if !tipClosed {
                    Text(hint).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity, minHeight: tipClosed ? 28 : 52)
            .padding(.vertical, tipClosed ? 10 : 14)
            .padding(.horizontal, 36)
            if !tipClosed {
                Button { state.perform?(.demo) } label: {
                    Image(systemName: "hand.tap")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 28, height: 28)
                        .background(.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .accessibilityLabel("Show me how")
                Button { tipClosed = true } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 28, height: 28)
                        .background(.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(10)
                .accessibilityLabel("Close tips")
            }
        }
        .frame(maxWidth: 560)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .animation(.easeOut(duration: 0.12), value: headline)
    }

    /// What the held or chosen button does, and what to try next.
    private var caption: some View {
        VStack(spacing: 4) {
            Text(headline).font(.headline).multilineTextAlignment(.center)
                .contentTransition(.opacity)
            Text(hint).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 52)
        .animation(.easeOut(duration: 0.12), value: headline)
    }

    /// A control's printed name and what it does with this profile.
    private func name(of source: GuideSource) -> (String, String) {
        (state.kind.label(for: source).localized, profile.guideTagText(for: source, menuTrigger: trigger, wii: drawnWii) ?? "Nothing".localized)
    }

    private func name(of part: ControllerPart) -> (String, String)? {
        switch part {
        case .modern(let source): name(of: source)
        case .dpad(let direction): name(of: GuideSource(StickDirection(direction)))
        case .menu: name(of: GuideSource.menu)
        case .console: nil
        }
    }

    private var headline: String {
        if let pressed = state.pressed, let (mine, theirs) = name(of: pressed) {
            return String(format: "%@ → %@".localized, mine, theirs)
        }
        if let line = state.stickLine { return line }
        if let selection {
            let (mine, theirs) = name(of: selection)
            return String(format: "%@ → %@".localized, mine, theirs)
        }
        return state.isConnected ? "Press any button".localized : "Connect a controller".localized
    }

    private var hint: String {
        if state.isConnected {
            let how = pro.isPro ? "Tap a button or stick on either controller, then its partner on the other. Hold a button for turbo.".localized
                : "Each button lights up on both controllers. With Texel Pro, tap a button, then its partner on the other controller.".localized
            guard state.modelKey != nil else { return how }
            // The controller's own way to the Controller model list.
            return how + " " + String(format: "Not your controller? Hold %@ to choose its model.".localized, state.kind.label(for: .south).localized)
        }
        return "Pair one in the iPhone’s Bluetooth settings, then press its buttons here. You can also tap a button below.".localized
    }
}

/// Opens the guide for one console from the game menus: the game's own profile, the console's, or the standard layout.
/// The standard layout becomes a saved profile only when something is changed.
struct ControllerGuideSheet: View {
    let system: GameSystem
    var game: Game? = nil

    @Environment(MappingStore.self) private var mappings
    @Environment(ProStore.self) private var pro
    @Environment(\.dismiss) private var dismiss
    @State private var selection: GuideSource?
    @State private var createdID: UUID?
    @State private var confirmingReset = false
    @State private var showPaywall = false
    @State private var choosingGames = false
    @Environment(LibraryStore.self) private var library
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.verticalSizeClass) private var heightClass

    private var profile: MappingProfile {
        if let id = createdID, let made = mappings.profile(id) { return made }
        if let game, let active = mappings.active(for: game, isPro: pro.isPro) { return active }
        return mappings.defaultProfile(for: system) ?? MappingProfile(name: "Standard layout", system: system)
    }

    /// The Wii controller the guide draws: the one this game is played with, as the game itself starts with it; opened
    /// for the console alone, the one chosen for all Wii games. Found once (what a disc suggests is read from its
    /// file), then whatever the player picks in the guide.
    private var wiiController: WiiController {
        guard system == .wii else { return .nunchuk }
        if let wiiPicked { return wiiPicked }
        if let found = wiiFound.value { return found }
        let found = game.map { WiiController.inUse(for: $0, disc: library.fileURL(for: $0)) } ?? WiiController.inUse()
        wiiFound.value = found
        return found
    }

    private final class Found { var value: WiiController? }
    @State private var wiiFound = Found()
    @State private var wiiPicked: WiiController?

    /// The guide's Wii controller menu: saved where Game settings keeps it, for this game or for every Wii game, so
    /// the game is played with the controller the buttons were just set for.
    private func pickWii(_ controller: WiiController) {
        Self.saveWii(controller, for: game)
        selection = nil
        wiiPicked = controller
    }

    static func saveWii(_ controller: WiiController, for game: Game?, defaults: UserDefaults = .standard) {
        if let game {
            var preferences = GamePreferences.read(game, from: defaults)
            preferences.wiiController = controller
            preferences.save(game.id, to: defaults)
        } else {
            var preferences = GamePreferences.readConsole(.wii, from: defaults)
            preferences.wiiController = controller
            preferences.saveConsole(.wii, to: defaults)
        }
    }

    /// This game has a profile of its own.
    private var gameOwnsProfile: Bool { game.map { mappings.choice(for: $0) != nil } ?? false }

    /// Changes the profile in use, saving the standard layout as a new profile the first time it changes.
    private func save(_ change: (inout MappingProfile) -> Void) {
        var copy = profile
        if mappings.profile(copy.id) == nil {
            copy = mappings.add(name: String(format: "My %@ layout".localized, system.name), system: system)
            createdID = copy.id
        }
        change(&copy)
        mappings.update(copy)
    }

    /// Makes `chosen` the profile in use: this game's own if it has one, otherwise the console's.
    private func use(_ chosen: MappingProfile) {
        if let game, gameOwnsProfile { mappings.setChoice(chosen, for: game) } else { mappings.setDefault(chosen, for: system) }
        createdID = nil
        selection = nil
    }

    private func saveAsNew() {
        let existing = mappings.profiles(for: system)
        guard pro.isPro || existing.count < MappingStore.freeProfilesPerSystem else { showPaywall = true; return }
        let made = mappings.add(name: String(format: "Layout %lld".localized, existing.count + 1), system: system, copying: profile)
        use(made)
    }

    private func setGameOnly(_ on: Bool) {
        guard let game else { return }
        guard pro.isPro else { showPaywall = true; return }
        if on {
            // The game gets a copy of the layout shown, named after it, so changing it later leaves the console's alone.
            let own = mappings.add(name: game.title, system: system, copying: profile)
            mappings.setChoice(own, for: game)
        } else {
            let own = mappings.choice(for: game)
            mappings.setChoice(nil, for: game)
            // The copy made for this game goes too, unless the console or another game uses it.
            if let own, own.name == game.title, mappings.defaultProfile(for: system)?.id != own.id,
               !mappings.gameChoices.values.contains(own.id) {
                mappings.delete(own)
            }
        }
        createdID = nil
    }

    /// Gives `target` this layout, or (when it already has it) hands it back to the console's layout. Pro.
    private func toggle(_ target: Game) {
        guard pro.isPro else { showPaywall = true; return }
        if mappings.choice(for: target)?.id == profile.id {
            mappings.setChoice(nil, for: target)
        } else {
            if mappings.profile(profile.id) == nil { save { _ in } }
            mappings.setChoice(profile, for: target)
        }
        createdID = nil
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// Opened from a game: its cover on the left, and one tap saves this layout for it alone.
    @ViewBuilder private var gameAccessory: some View {
        if let game {
            let saved = gameOwnsProfile
            Button { setGameOnly(!saved) } label: {
                HStack(spacing: 10) {
                    GameArtwork(game: game, showsTitle: false, showsSystemTag: false)
                        .frame(width: 38, height: 38)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(saved ? "Saved for this game" : "Save for this game")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(saved ? Theme.v : .white)
                        Text(game.title)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: saved ? "checkmark.circle.fill" : (pro.isPro ? "plus.circle" : "lock.fill"))
                        .font(.title3)
                        .foregroundStyle(saved ? Theme.v : .white.opacity(0.85))
                }
                .padding(.leading, 6)
                .padding(.trailing, 14)
                .padding(.vertical, 6)
                .frame(maxWidth: 420)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .liquidGlassCapsule()
            .padding(.horizontal, 16)
            .accessibilityLabel(String(format: (saved ? "Saved for %@" : "Save for %@").localized, game.title))
        }
    }

    var body: some View {
        NavigationStack {
            ControllerGuide3D(profile: profile, selection: $selection, onClose: { dismiss() }, fullScreen: true,
                              saturn3DPad: game.map { $0.system == .saturn && GamePreferences.read($0).saturn3DPad == true } ?? false,
                              wii: wiiController,
                              onWiiChange: system == .wii ? { pickWii($0) } : nil,
                              accessory: game == nil ? nil : AnyView(gameAccessory)) { change in
                save(change)
            }
            .navigationTitle("Controller guide")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .cancellationAction) {
                    // Back to the console's standard layout: buttons by position, sticks as they are, no shortcuts.
                    // An arrow on an upright phone, so a long word ("Réinitialiser", "Zurücksetzen") leaves the title
                    // room (store screenshots, 19 Dec 2026); the word where there is space.
                    Button { confirmingReset = true } label: {
                        if uprightPhone { Label("Reset", systemImage: "arrow.counterclockwise").labelStyle(.iconOnly) } else { Text("Reset") }
                    }
                        .accessibilityLabel("Reset")
                        .disabled(profile.isStandard)
                        .alert(String(format: "Reset the %@ layout?".localized, system.name), isPresented: $confirmingReset) {
                            Button("Reset", role: .destructive) {
                                save { $0.resetToStandard() }
                                selection = nil
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Every button, stick and shortcut goes back to its standard job.")
                        }
                }
                ToolbarItem(placement: .principal) { profileMenu }
            }
            .sheet(isPresented: $showPaywall) { PaywallView(highlight: .mapping) }
            .sheet(isPresented: $choosingGames) {
                GameLayoutPicker(system: system, profile: profile, toggle: toggle)
                    .presentationDetents([.medium, .large])
            }
        }
    }

    /// Room for the title between Reset and Done: an upright phone has little; sideways and on iPad there is plenty.
    private var uprightPhone: Bool { widthClass == .compact && heightClass == .regular }
    private var titleWidth: CGFloat { uprightPhone ? 190 : 340 }

    /// The profile in use, and the others for this console, without leaving the guide.
    private var profileMenu: some View {
        Menu {
            Section(String(format: "%@ profiles".localized, system.name)) {
                ForEach(mappings.profiles(for: system)) { option in
                    Button { use(option) } label: {
                        if option.id == profile.id { Label(option.name.localized, systemImage: "checkmark") } else { Text(option.name.localized) }
                    }
                }
            }
            Button { saveAsNew() } label: { Label("Save as new profile", systemImage: "plus.square.on.square") }
            if game != nil {
                Toggle(isOn: Binding(get: { gameOwnsProfile }, set: { setGameOnly($0) })) {
                    Label("Use for this game only", systemImage: "gamecontroller")
                }
            } else if !library.games(in: system).isEmpty {
                Button { choosingGames = true } label: { Label("Save for a game…", systemImage: "square.stack") }
            }
        } label: {
            VStack(spacing: 0) {
                Text("Controller guide").font(.headline).foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.7)
                HStack(spacing: 3) {
                    // A game's name as the profile ran under Reset and Done on an upright phone (Hernan, iPhone 18 Pro,
                    // 19 Dec 2026): the line now stays between them and shortens in the middle.
                    Text(profile.name.localized).lineLimit(1).minimumScaleFactor(0.85).truncationMode(.middle)
                    if gameOwnsProfile { Text("· this game".localized).lineLimit(1).layoutPriority(1) }
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: titleWidth)
        }
        .accessibilityLabel(String(format: "Profile: %@".localized, profile.name.localized))
    }
}

/// The console's games, each with its cover on the left: tap one to save the layout shown for that game alone, tap it
/// again to hand it back to the console's layout.
private struct GameLayoutPicker: View {
    let system: GameSystem
    let profile: MappingProfile
    let toggle: (Game) -> Void

    @Environment(LibraryStore.self) private var library
    @Environment(MappingStore.self) private var mappings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(library.games(in: system)) { game in
                        let own = mappings.choice(for: game)
                        let uses = own?.id == profile.id
                        Button { toggle(game) } label: {
                            HStack(spacing: 12) {
                                GameArtwork(game: game, showsTitle: false, showsSystemTag: false)
                                    .frame(width: 44, height: 44)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(game.title).foregroundStyle(.primary).lineLimit(2)
                                    Text(own.map { $0.name.localized } ?? "Console layout".localized)
                                        .font(.caption)
                                        .foregroundStyle(uses ? Theme.v : .secondary)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: uses ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(uses ? Theme.v : .secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(uses ? .isSelected : [])
                    }
                } footer: {
                    Text(String(format: "Games you tick use “%@” instead of the console’s layout.".localized, profile.name.localized))
                }
            }
            .navigationTitle("Save for a game")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

#if DEBUG
/// Debug builds only: every console controller next to any modern controller, with no controller connected, for
/// reviewing the 3D models. Settings › 3D model gallery, or launch with `-guideGallery`.
struct ControllerModelGallery: View {
    @Environment(\.dismiss) private var dismiss
    @State private var system = GameSystem.n64
    @State private var kind = ModernControllerKind.dualSense
    @State private var selection: GuideSource?
    @State private var profile = MappingProfile(name: "Gallery", system: .n64)
    @State private var confirmingReset = false

    private let systems = GameSystem.allCases.filter(\.supportsMapping)

    var body: some View {
        // The same full-screen layout as the real guide, with a small picker bar for stepping through the models.
        NavigationStack {
            ControllerGuide3D(profile: profile, selection: $selection, forcedKind: kind, fullScreen: true) { change in
                change(&profile)
            }
                .id(system)
                .safeAreaInset(edge: .top) {
                    HStack(spacing: 8) {
                        stepper(title: system.tag, back: { step(&system, in: systems, by: -1) }, forward: { step(&system, in: systems, by: 1) })
                        stepper(title: kind.title, back: { step(&kind, in: ModernControllerKind.allCases, by: -1) },
                                forward: { step(&kind, in: ModernControllerKind.allCases, by: 1) })
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: 620)
                }
                .navigationTitle("Controller guide")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.hidden, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Reset") { confirmingReset = true }
                            .alert(String(format: "Reset the %@ layout?".localized, system.name), isPresented: $confirmingReset) {
                                Button("Reset", role: .destructive) { profile.resetToStandard(); selection = nil }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("Every button, stick and shortcut goes back to its standard job.")
                            }
                    }
                }
        }
    }

    private func stepper(title: String, back: @escaping () -> Void, forward: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            Button(action: back) { Image(systemName: "chevron.left").frame(width: 36, height: 34) }
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity)
            Button(action: forward) { Image(systemName: "chevron.right").frame(width: 36, height: 34) }
        }
        .background(.ultraThinMaterial, in: Capsule())
    }

    private func step<T: Equatable>(_ value: inout T, in all: [T], by delta: Int) {
        guard let index = all.firstIndex(of: value) else { return }
        value = all[(index + delta + all.count) % all.count]
        selection = nil
        profile = MappingProfile(name: "Gallery", system: system)
    }
}
#endif

private extension View {
    /// Liquid Glass capsule on iOS 26 and later, a material capsule before that.
    /// No system edge effect on this scroll view (iOS 26): it draws its own fade.
    @ViewBuilder func withoutScrollEdgeEffect() -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectHidden(true, for: .all)
        } else {
            self
        }
    }

    @ViewBuilder func liquidGlassCapsule() -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: Capsule())
        } else {
            background(.ultraThinMaterial, in: Capsule())
        }
    }
}

/// A rendered layout card waiting to be shared.
private struct SharedCard: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// The system share sheet.
private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// The layout card as a share item, so the share sheet's header shows the card and its title instead of a blank icon.
private final class CardItem: NSObject, UIActivityItemSource {
    let image: UIImage
    let title: String
    init(image: UIImage, title: String) {
        self.image = image
        self.title = title
    }
    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { image }
    func activityViewController(_ controller: UIActivityViewController, itemForActivityType type: UIActivity.ActivityType?) -> Any? { image }
    func activityViewControllerLinkMetadata(_ controller: UIActivityViewController) -> LPLinkMetadata? {
        let metadata = LPLinkMetadata()
        metadata.title = title
        metadata.imageProvider = NSItemProvider(object: image)
        metadata.iconProvider = NSItemProvider(object: image)
        return metadata
    }
}

/// Tunes one of the player's sticks: a dead zone, how quickly it reaches full tilt, and inverted up and down, with a
/// live view of the stick before and after.
struct StickTunerView: View {
    let side: StickSide
    let kind: ModernControllerKind
    @State var tuning: StickMapping
    let live: ControllerGuideState
    let save: (StickMapping) -> Void
    @Environment(\.dismiss) private var dismiss

    init(side: StickSide, kind: ModernControllerKind, tuning: StickMapping, live: ControllerGuideState, save: @escaping (StickMapping) -> Void) {
        self.side = side
        self.kind = kind
        _tuning = State(initialValue: tuning)
        self.live = live
        self.save = save
    }

    private var raw: SIMD2<Float> { side == .left ? live.liveSticks.left : live.liveSticks.right }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        preview.frame(width: 150, height: 150)
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                } footer: {
                    Text("Move the stick to see it here: the outline is your stick, the dot is what the game gets.")
                }
                Section {
                    VStack(alignment: .leading) {
                        Text(String(format: "Dead zone: %lld%%".localized, Int(tuning.deadZone * 100)))
                        Slider(value: $tuning.deadZone, in: 0...0.4)
                    }
                    VStack(alignment: .leading) {
                        Text(String(format: "Sensitivity: %.1f×".localized, tuning.sensitivity))
                        Slider(value: $tuning.sensitivity, in: 0.5...2)
                    }
                    Toggle("Invert up and down", isOn: $tuning.invertY)
                }
                Section {
                    Button("Reset this stick", role: .destructive) {
                        tuning.deadZone = 0
                        tuning.sensitivity = 1
                        tuning.invertX = false
                        tuning.invertY = false
                    }
                    .disabled(tuning.deadZone == 0 && tuning.sensitivity == 1 && !tuning.invertX && !tuning.invertY)
                }
            }
            .navigationTitle((side == .left ? "Your left stick" : "Your right stick").localized)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onChange(of: tuning) { _, value in save(value) }
        }
    }

    private var preview: some View {
        GeometryReader { proxy in
            let radius = min(proxy.size.width, proxy.size.height) / 2
            let tuned = tuning.apply(x: raw.x, y: raw.y)
            ZStack {
                Circle().strokeBorder(.white.opacity(0.35), lineWidth: 2)
                Circle().fill(Color(MappingSceneView.Coordinator.currentColor).opacity(0.25))
                    .frame(width: radius * 2 * CGFloat(tuning.deadZone), height: radius * 2 * CGFloat(tuning.deadZone))
                Circle().strokeBorder(.white, lineWidth: 2).frame(width: 18, height: 18)
                    .offset(x: CGFloat(raw.x) * radius * 0.9, y: CGFloat(-raw.y) * radius * 0.9)
                Circle().fill(Theme.v).frame(width: 12, height: 12)
                    .offset(x: CGFloat(tuned.x) * radius * 0.9, y: CGFloat(-tuned.y) * radius * 0.9)
            }
        }
    }
}
