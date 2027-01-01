import SwiftUI

struct SettingsView: View {
    /// "1.0.6 (21)": the version and the build, so a tester can tell builds of the same version apart.
    static var versionAndBuild: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        guard let build = info?["CFBundleVersion"] as? String, !build.isEmpty else { return version }
        return "\(version) (\(build))"
    }

    @Environment(AppModel.self) private var app
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var coverStatus: String?
    #if DEBUG
    @State private var showModelGallery = false
    #endif
    @State private var showPaywall = false
    /// The Pro feature the paywall opens on: nil from the Texel Pro row, Screen effects from a locked effect.
    @State private var paywallHighlight: ProFeature?
    @Environment(ProStore.self) private var pro
    @Environment(PatreonMembership.self) private var patreon
    @Environment(ControllerManager.self) private var pad
    @AppStorage(PadHaptics.preference) private var controlHaptics = true
    @AppStorage("showClockInGame") private var showClockInGame = false
    @AppStorage(GameSound.silentModeKey) private var gameSoundInSilentMode = false
    @AppStorage(LibraryTap.preferenceKey) private var tapToPlay = false
    @AppStorage(LandscapeLock.preferenceKey) private var landscapeLock = LandscapeLock.Mode.never
    @AppStorage(CompatibilityCard.preferenceKey) private var showGameTestResults = true
    @AppStorage(GameInfoBar.preferenceKey) private var showGameInfoBar = true
    @AppStorage(LibraryColumns.preferenceKey) private var libraryColumns = LibraryColumns.standard
    @AppStorage(FrameRate.showKey) private var showFrameRate = false
    @AppStorage(PerformanceProfile.preferenceKey) private var performanceProfile = PerformanceProfile.balanced
    /// Empty is Automatic: the iPhone's language.
    @AppStorage(GameLanguage.preferenceKey) private var gameLanguage = ""
    @AppStorage(SwitchPlayerName.key) private var switchPlayerName = ""
    @AppStorage(ScreenEffect.handheldPreferenceKey) private var handheldEffect = ScreenEffect.none
    @AppStorage(ScreenEffect.tvPreferenceKey) private var tvEffect = ScreenEffect.none
    @AppStorage(ControllerPicture.preferenceKey) private var controllerPicture = ControllerPicture.fit
    @AppStorage(ControllerPicture.touchPreferenceKey) private var touchPicture = ControllerPicture.fit
    @AppStorage(MenuTrigger.preferenceKey) private var menuTrigger = MenuTrigger.menuButton
    @AppStorage(OnScreenButtonMode.menuKey) private var onScreenMenu = OnScreenButtonMode.show
    @AppStorage(OnScreenButtonMode.rewindKey) private var onScreenRewind = OnScreenButtonMode.show
    @AppStorage(RewindShortcut.preferenceKey) private var rewindShortcut = RewindShortcut.triggers
    @AppStorage(RewindShortcut.ps2PreferenceKey) private var ps2RewindShortcut = RewindShortcut.off
    @State private var searchingCovers = false
    @State private var showOnboarding = false
    /// Test hook: `-openFeatureIdeas` opens Settings › Help and feedback › Feature ideas at launch.
    @State private var showIdeas = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-openFeatureIdeas")
        #else
        false
        #endif
    }()
    #if DEBUG
    // Test hooks: `-openProblemReport` opens Report a problem, `-openHelp` Help and answers, and
    // `-openHelpArticle <id>` Help and answers on that article (screenshots, UI checks).
    @State private var openProblemReport = ProcessInfo.processInfo.arguments.contains("-openProblemReport")
    @State private var openHelp = ProcessInfo.processInfo.arguments.contains("-openHelp")
        || ProcessInfo.processInfo.arguments.contains("-openHelpArticle")
    // Test hooks: `-showSettings -openLabs` or `-showSettings -openSupporters` open those pages (screenshots, UI checks).
    @State private var openLabs = ProcessInfo.processInfo.arguments.contains("-openLabs")
    @State private var openSupporters = ProcessInfo.processInfo.arguments.contains("-openSupporters")
    // `-showSettings -openMenuMusic` opens Menu music.
    @State private var openMenuMusic = ProcessInfo.processInfo.arguments.contains("-openMenuMusic")
    // `-showSettings -openCloudSync` opens Cloud Sync (two-simulator sync checks).
    @State private var openCloudSync = ProcessInfo.processInfo.arguments.contains("-openCloudSync")
    #endif

    var body: some View {
        @Bindable var app = app
        NavigationStack {
            Form {
                Section {
                    Button { paywallHighlight = nil; showPaywall = true } label: {
                        HStack {
                            Label("Texel Pro", systemImage: "star")
                            Spacer()
                            Text(pro.isPro ? "Active" : "See plans").foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("settings.pro")
                    #if DEBUG && TEXEL_PRO_PREVIEW
                    Toggle("Unlock Pro for testing", isOn: Bindable(pro).previewUnlock)
                    #elseif DEBUG
                    // Debug builds only, never in the App Store build: see the free app on a phone that owns Pro.
                    Toggle(isOn: Bindable(pro).debugForceFree) {
                        Label { Text(verbatim: "Test as free (no Pro)") } icon: { Image(systemName: "ladybug") }
                    }
                    .accessibilityIdentifier("settings.debugForceFree")
                    // Debug builds only: Pro on a test phone, whose real purchase the test store doesn't see.
                    Toggle(isOn: Bindable(pro).debugForcePro) {
                        Label { Text(verbatim: "Test with Pro") } icon: { Image(systemName: "ladybug") }
                    }
                    .accessibilityIdentifier("settings.debugForcePro")
                    Toggle(isOn: Binding(get: { UserDefaults.standard.bool(forKey: "debug.ps2Overlay") },
                                         set: { UserDefaults.standard.set($0, forKey: "debug.ps2Overlay") })) {
                        Label { Text(verbatim: "Show PS2 resolution and FPS") } icon: { Image(systemName: "ladybug") }
                    }
                    #endif
                    #if TEXEL_OUTSIDE_STORE
                    if LicenseConfig.available {
                        NavigationLink { LicenseView() } label: { Label("License key", systemImage: "key") }
                            .accessibilityIdentifier("settings.license")
                    }
                    #endif
                    NavigationLink { TexelLabsView() } label: { Label("Texel Labs", systemImage: "flask") }
                        .accessibilityIdentifier("settings.labs")
                    NavigationLink { SupportersView() } label: { Label("Supporters", systemImage: "heart") }
                        .accessibilityIdentifier("settings.supporters")
                    // The US App Store only; elsewhere Settings doesn't mention Patreon.
                    if patreon.showsPatreon { BecomePatronButton() }
                }
                Section {
                    Picker("Home layout", selection: $app.layoutMode) {
                        ForEach(AppModel.LayoutMode.allCases) { Text($0.label.localized).padFormChosen($0 == app.layoutMode).tag($0) }
                    }
                    NavigationLink { AppIconPicker() } label: {
                        HStack {
                            Label("App icon", systemImage: "app.badge")
                            Spacer()
                            if !pro.isPro { ProBadge() }
                        }
                    }
                    .accessibilityIdentifier("settings.appIcon")
                    NavigationLink { MenuMusicView() } label: { Label("Menu music", systemImage: "music.note") }
                        .accessibilityIdentifier("settings.menuMusic")
                    NavigationLink { NewsSettingsView() } label: { Label("News", systemImage: "bell") }
                        .accessibilityIdentifier("settings.news")
                } footer: {
                    Text("Automatic switches to the grid when a controller connects and back to touch when it disconnects.")
                }
                Section {
                    Toggle("Tap a game to play", isOn: $tapToPlay)
                        .accessibilityIdentifier("settings.tapToPlay")
                } footer: {
                    Text("Starts the game right away. Touch and hold a game for its page.")
                }
                Section {
                    Picker("Games per row", selection: Binding(get: { LibraryColumns.clamped(libraryColumns) },
                                                               set: { libraryColumns = $0 })) {
                        ForEach(LibraryColumns.choices, id: \.self) { count in
                            Text(count.formatted()).padFormChosen(count == LibraryColumns.clamped(libraryColumns)).tag(count)
                        }
                    }
                    .accessibilityIdentifier("settings.libraryColumns")
                } footer: {
                    Text("How many games the Library shows in a row with the iPhone upright. More games in a row means smaller covers. Sideways, the Library fits as many as the screen allows. On iPad, a higher number fits more games in every row.")
                }
                if UIDevice.current.userInterfaceIdiom == .phone && TexelLabs.isOn(.tvMode) {
                    Section {
                        Picker("Stay in landscape", selection: $landscapeLock) {
                            ForEach(LandscapeLock.Mode.allCases) { Text($0.label.localized).padFormChosen($0 == landscapeLock).tag($0) }
                        }
                        .accessibilityIdentifier("settings.landscapeLock")
                        .onChange(of: landscapeLock) {
                            UserDefaults.standard.set(true, forKey: LandscapeLock.askedKey)
                            LandscapeLock.apply()
                        }
                    } footer: {
                        Text("Texel and your games stay sideways, even with the iPhone standing upright in a dock. With a TV does this only while a TV is connected.")
                    }
                }
                Section {
                    Toggle("Show game test results", isOn: $showGameTestResults)
                        .accessibilityIdentifier("settings.gameTestResults")
                } footer: {
                    Text("How each game ran in Texel's tests and in player reports, on every game's page.")
                }
                Section {
                    Toggle("Show game info bar", isOn: $showGameInfoBar)
                        .accessibilityIdentifier("settings.gameInfoBar")
                } footer: {
                    Text("In the Grid layout, the bar at the bottom with the selected game’s name, console and size.")
                }
                Section {
                    Button {
                        searchingCovers = true
                        coverStatus = nil
                        Task {
                            let found = await library.findMissingArt()
                            coverStatus = found == 0 ? "Nothing new found" : found == 1 ? "Updated 1 game" : String(format: "Updated %lld games".localized, found)
                            searchingCovers = false
                        }
                    } label: {
                        HStack {
                            Text("Find missing artwork")
                            Spacer()
                            if searchingCovers { ProgressView() } else if let coverStatus { Text(coverStatus.localized).foregroundStyle(.secondary) }
                        }
                    }
                    .disabled(searchingCovers)
                    Button {
                        searchingCovers = true
                        coverStatus = nil
                        Task {
                            let found = await library.refreshAllArt()
                            coverStatus = String(format: "Updated %lld of %lld".localized, found, library.games.count)
                            searchingCovers = false
                        }
                    } label: {
                        Text("Fetch all artwork again")
                    }
                    .disabled(searchingCovers)
                } header: {
                    Text("Artwork")
                } footer: {
                    Text("Each game keeps wide art for an upright phone, portrait art for landscape grids, and its console's box scan for when one system is selected.")
                }
                Section {
                    NavigationLink { CloudSyncView() } label: { Label("Cloud Sync", systemImage: "icloud") }
                    NavigationLink { CloudGamesSettingsView() } label: { Label("Games in the cloud", systemImage: "icloud.and.arrow.down") }
                        .accessibilityIdentifier("settings.cloudGames")
                    NavigationLink { BackupView() } label: { Label("Backup", systemImage: "archivebox") }
                        .accessibilityIdentifier("settings.backup")
                    OtherEmulatorBackupButton()
                    NavigationLink { RetroAchievementsSettingsView() } label: { Label("RetroAchievements", systemImage: "trophy") }
                        .accessibilityIdentifier("settings.retroAchievements")
                }
                Section {
                    Button { showOnboarding = true } label: { Label("Welcome tour", systemImage: "hand.wave") }
                        .accessibilityIdentifier("settings.welcomeTour")
                    NavigationLink { AddingGamesGuide() } label: { Label("Adding games", systemImage: "questionmark.circle") }
                        .accessibilityIdentifier("settings.addingGames")
                    NavigationLink { SystemFilesView() } label: { Label("System files", systemImage: "key") }
                        .accessibilityIdentifier("settings.systemFiles")
                    NavigationLink { VitaSystemSettings() } label: { Label("PlayStation Vita", systemImage: "gamecontroller") }
                } footer: {
                    Text("Keys, BIOS and firmware from your own consoles. Most games don't need them.")
                }
                Section {
                    NavigationLink { SkinPickerView() } label: { Label("Controller skins", systemImage: "paintpalette") }
                    Toggle("Touch control haptics", isOn: $controlHaptics)
                    #if DEBUG
                    Button { showModelGallery = true } label: { Label("3D model gallery (debug)", systemImage: "cube.transparent") }
                        .fullScreenCover(isPresented: $showModelGallery) { Group { ControllerModelGallery() }.texelEnvironment() }
                    #endif
                    NavigationLink { MappingListView() } label: {
                        Label { VStack(alignment: .leading, spacing: 2) {
                            Text("Controller mapping")
                            Text("Profiles and the 3D controller guide").font(.caption).foregroundStyle(.secondary)
                        } } icon: { Image(systemName: "gamecontroller") }
                    }
                    controllerModelRow
                    Picker("With a controller", selection: $controllerPicture) {
                        ForEach(ControllerPicture.allCases) { Text($0.title.localized).padFormChosen($0 == controllerPicture).tag($0) }
                    }
                    .accessibilityIdentifier("settings.controllerPicture")
                    Picker("With touch controls", selection: $touchPicture) {
                        ForEach(ControllerPicture.touchCases) { Text($0.title.localized).padFormChosen($0 == touchPicture).tag($0) }
                    }
                    .accessibilityIdentifier("settings.touchPicture")
                } footer: {
                    Text(verbatim: ControllerPicture.footer.localized + " " + ControllerPicture.touchFooter.localized + " "
                         + ControllerPicture.touchScreenFooter.localized
                         + (pad.modelChoiceKey == nil ? "" : " " + "If the 3D controller guide draws a different controller from yours, or names its buttons wrongly, choose yours in Controller model. Each controller keeps its own choice.".localized))
                }
                Section {
                    Picker("Open the game menu with", selection: $menuTrigger) {
                        ForEach(MenuTrigger.allCases) { Text($0.title.localized).padFormChosen($0 == menuTrigger).tag($0) }
                    }
                    .accessibilityIdentifier("settings.menuTrigger")
                    Picker("On-screen menu button", selection: $onScreenMenu) {
                        ForEach(OnScreenButtonMode.menuChoices) { Text($0.title.localized).padFormChosen($0 == onScreenMenu).tag($0) }
                    }
                    .accessibilityIdentifier("settings.onScreenMenu")
                    Picker("On-screen rewind button", selection: $onScreenRewind) {
                        ForEach(OnScreenButtonMode.rewindChoices) { Text($0.title.localized).padFormChosen($0 == onScreenRewind).tag($0) }
                    }
                    .accessibilityIdentifier("settings.onScreenRewind")
                } header: {
                    Text("Game menu with a controller")
                } footer: {
                    Text(verbatim: menuTrigger.summary.localized + " " + onScreenMenu.menuSummary.localized + " "
                         + "The on-screen buttons are for play with a controller, when the touch controls are hidden. A controller profile and each game can choose their own.".localized)
                }
                .onChange(of: menuTrigger) { _, trigger in
                    // The menu wins a shared button: rewind goes back to the triggers, which no menu choice uses.
                    if rewindShortcut.collides(with: trigger) { rewindShortcut = .triggers }
                    if ps2RewindShortcut.collides(with: trigger) { ps2RewindShortcut = .off }
                }
                Section {
                    Picker("Rewind with", selection: $rewindShortcut) {
                        // A combination that would also open the menu isn't offered.
                        ForEach(RewindShortcut.allCases.filter { !$0.collides(with: menuTrigger) || $0 == rewindShortcut }) {
                            Text($0.title.localized).padFormChosen($0 == rewindShortcut).tag($0)
                        }
                    }
                    .accessibilityIdentifier("settings.rewindShortcut")
                    // PS2 games hold the shoulders and triggers together, so PS2 has its own choice, off by default.
                    Picker("PlayStation 2: Rewind with", selection: $ps2RewindShortcut) {
                        ForEach(RewindShortcut.ps2Choices.filter { !$0.collides(with: menuTrigger) || $0 == ps2RewindShortcut }) {
                            Text($0.title.localized).padFormChosen($0 == ps2RewindShortcut).tag($0)
                        }
                    }
                    .accessibilityIdentifier("settings.ps2RewindShortcut")
                } header: {
                    Text("Rewind with a controller")
                } footer: {
                    Text(verbatim: rewindShortcut.summary.localized + " "
                         + "Its buttons don't reach the game while they open rewind. Rewind is part of Texel Pro.".localized + " "
                         + "PlayStation 2 games often hold L1 + R1 or L2 + R2 together, so PS2 has its own choice without them, off unless you pick one. Its rewind screen shows your save states.".localized)
                }
                Section {
                    Picker("Performance profile", selection: $performanceProfile) {
                        ForEach(PerformanceProfile.allCases) { profile in
                            Text(profile.title.localized).padFormChosen(profile == performanceProfile).tag(profile)
                        }
                    }
                    .accessibilityIdentifier("settings.performanceProfile")
                } footer: {
                    Text(verbatim: performanceProfile.summary.localized + " "
                         + "Applies to GameCube, Wii, 3DS, Nintendo 64, PSP and PS2 games the next time you start one. Each game can choose its own in its settings.".localized)
                }
                Section {
                    Picker("Game language", selection: $gameLanguage) {
                        Text(String(format: "Automatic (%@)".localized, GameLanguage.automatic().title)).padFormChosen(gameLanguage.isEmpty).tag("")
                        ForEach(GameLanguage.allCases) { Text(verbatim: $0.title).padFormChosen($0.rawValue == gameLanguage).tag($0.rawValue) }
                    }
                    .accessibilityIdentifier("settings.gameLanguage")
                } footer: {
                    Text("The language consoles tell games to use, where both offer it (DS, 3DS, GameCube, Wii, Wii U, Switch, PSP, Vita, Dreamcast, Sega Saturn). Automatic follows your iPhone's language. Each game can choose its own in its settings.")
                }
                Section {
                    LabeledContent("Player name") {
                        TextField("Player name", text: $switchPlayerName, prompt: Text(verbatim: SwitchPlayerName.fallback))
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onChange(of: switchPlayerName) { _, value in
                                let limited = SwitchPlayerName.limited(value)
                                if limited != value { switchPlayerName = limited }
                            }
                            .accessibilityIdentifier("settings.switchPlayerName")
                    }
                } footer: {
                    Text("The name Nintendo Switch games call you, up to 10 characters. A change applies the next time you start a game, and your saves stay.")
                }
                Section {
                    Picker("Handhelds", selection: effectSelection($handheldEffect)) {
                        ForEach(ScreenEffect.choices(forGroup: ScreenEffect.handhelds)) { effectOption($0, chosen: $0 == handheldEffect) }
                    }
                    .accessibilityIdentifier("settings.screenEffect.handheld")
                    Picker("TV consoles", selection: effectSelection($tvEffect)) {
                        ForEach(ScreenEffect.choices(forGroup: ScreenEffect.tvConsoles)) { effectOption($0, chosen: $0 == tvEffect) }
                    }
                    .accessibilityIdentifier("settings.screenEffect.tv")
                } header: {
                    Text("Screen effect")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("LCD grid shows the lines between a handheld screen's pixels; CRT adds a tube TV's scanlines, colour mask, glow and curve; Scanlines is a lighter CRT look. With Texel Pro: Game Boy green turns Game Boy, Game Boy Color and Game Boy Advance games into the original Game Boy's greens; Soft LCD adds an early handheld screen's trails; Arcade CRT is a curved arcade monitor. Handhelds are Game Boy, Game Boy Color, Game Boy Advance, DS and PSP; TV consoles are NES, Super NES, Genesis, Sega Saturn, Nintendo 64 and PlayStation. Each game can choose its own in its settings.")
                        Text("Handheld screen shaders, for DS and Game Boy games: Original colours shows the colours of the console's own screen; DS LCD adds the DS screen's colours and fine grid; LCD subpixels shows the red, green and blue stripes inside each pixel; Dot matrix draws each pixel as a round dot.")
                    }
                }
                Section {
                    DualScreenPicker(system: .nds)
                    DualScreenPicker(system: .n3ds)
                }
                Section {
                    Toggle("Play game sound in Silent Mode", isOn: $gameSoundInSilentMode)
                        .accessibilityIdentifier("settings.gameSoundInSilentMode")
                        .onChange(of: gameSoundInSilentMode) { GameSound.apply() }
                } footer: {
                    Text("Games play their sound even when your iPhone or iPad is set to Silent. Menu music and interface sounds still follow Silent Mode.")
                }
                Section {
                    Toggle("Show the time while playing", isOn: $showClockInGame)
                    Toggle("Show the frame rate while playing", isOn: $showFrameRate)
                } footer: {
                    Text("A faint clock and a frames-per-second counter in the corner of the game screen. Most games run at 60 or 30 fps when at full speed.")
                }
                ContactDeveloperSection()
                #if !TEXEL_OUTSIDE_STORE
                TipJarSection()
                #endif
                Section("Controller") {
                    LabeledContent("Move", value: "D-pad or left stick")
                    if tapToPlay {
                        LabeledContent("Play", value: "A")
                        LabeledContent("Game details", value: "X")
                    } else {
                        LabeledContent("Open", value: "A")
                    }
                    LabeledContent("Back", value: "B")
                    LabeledContent("Favorite", value: "Y")
                    LabeledContent("Switch tab", value: "L1 / R1")
                    LabeledContent("Quick menu", value: "Menu")
                }
                Section {
                    LabeledContent("Archives", value: "ZIP, 7z, RAR, tar, gzip, xz, bzip2")
                    LabeledContent("Version", value: Self.versionAndBuild)
                    NavigationLink { LicensesView() } label: {
                        Label("Open-source licenses", systemImage: "doc.text")
                    }
                    .accessibilityIdentifier("settings.licenses")
                } header: {
                    Text("About")
                } footer: {
                    Text("Texel plays games you own. Add files from the Files app or open an archive with Texel.")
                }
                MoreAppsSection()
                MadeInPuertoRico()
            }
            .sheet(isPresented: $showPaywall, onDismiss: { paywallHighlight = nil }) { Group { PaywallView(highlight: paywallHighlight) }.texelEnvironment() }
            .fullScreenCover(isPresented: $showOnboarding) { Group {
                OnboardingView { addGames in
                    guard addGames else { return }
                    // Add games opens from the library, so Settings closes first.
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { app.showAddGames = true }
                }
            }.texelEnvironment() }
            .navigationDestination(isPresented: $showIdeas) { IdeasView() }
            #if DEBUG
            .navigationDestination(isPresented: $openLabs) { TexelLabsView() }
            .navigationDestination(isPresented: $openProblemReport) { GeneralProblemReport() }
            .navigationDestination(isPresented: $openHelp) {
                let arguments = ProcessInfo.processInfo.arguments
                HelpView(articleID: arguments.firstIndex(of: "-openHelpArticle").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil })
            }
            .navigationDestination(isPresented: $openSupporters) { SupportersView() }
            .navigationDestination(isPresented: $openMenuMusic) { MenuMusicView() }
            .navigationDestination(isPresented: $openCloudSync) { CloudSyncView() }
            #endif
            .softScrollEdges()
            .accessibilityIdentifier("settings.form")
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        // The d-pad moves through every row of Settings and the pages it opens; B goes back, and closes Settings.
        .padNavigatesForms("settings") { dismiss() }
    }

    /// The connected controller's model: Automatic (what Texel recognised) or the one chosen, for when Texel draws or
    /// names it wrongly. The same choice as the 3D guide's "Controller: …" menu. A page of options with a controller.
    @ViewBuilder private var controllerModelRow: some View {
        if let key = pad.modelChoiceKey {
            Picker(selection: Binding(get: { pad.chosenModel?.rawValue ?? "" },
                                      set: { ControllerModelChoice.set(ModernControllerKind(rawValue: $0), forKey: key) })) {
                Text(String(format: "Automatic (%@)".localized, pad.detectedModel.modelTitle.localized))
                    .padFormChosen(pad.chosenModel == nil).tag("")
                ForEach(ModernControllerKind.allCases, id: \.self) { kind in
                    Text(kind.modelTitle.localized).padFormChosen(pad.chosenModel == kind).tag(kind.rawValue)
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Controller model")
                    Text(verbatim: controllerName).font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("settings.controllerModel")
        }
    }

    /// The connected controller's own name, as it reports it.
    private var controllerName: String {
        #if DEBUG
        if TestHooks.kind != nil || (pad.name.isEmpty && ControllerManager.simulatesController) { return "Simulated controller" }
        #endif
        return pad.name
    }

    /// A screen effect choice in Settings' menus, with a lock on the Pro ones when Pro isn't active.
    @ViewBuilder private func effectOption(_ effect: ScreenEffect, chosen: Bool) -> some View {
        if effect.isPro && !pro.isPro {
            Label(effect.title.localized + " · Pro", systemImage: "lock.fill").padFormChosen(chosen).tag(effect)
        } else {
            Text(effect.title.localized).padFormChosen(chosen).tag(effect)
        }
    }

    /// Choosing a Pro effect without Pro opens the paywall instead.
    private func effectSelection(_ value: Binding<ScreenEffect>) -> Binding<ScreenEffect> {
        Binding {
            value.wrappedValue
        } set: { effect in
            if effect.isPro && !pro.isPro {
                paywallHighlight = .screenEffects
                showPaywall = true
            } else {
                value.wrappedValue = effect
            }
        }
    }
}

