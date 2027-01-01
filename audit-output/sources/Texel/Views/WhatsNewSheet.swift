import SwiftUI

/// What changed in this version, shown once on the first launch after an update (not on a fresh install, where there
/// is nothing to compare with). Edit `items` and `version` for each release; the App Store notes in
/// `Config/AppStoreRelease.md` say the same in more words.
enum WhatsNew {
    struct Item: Identifiable {
        let symbol: String
        let title: String
        let detail: String
        var id: String { title }
    }

    static let version = "1.0.10"

    static let items: [Item] = {
        var items = [
            Item(symbol: "gamecontroller", title: "Your controller, in 3D",
                 detail: "See your controller next to the console's. Tap a button, a stick or the d-pad and choose what it does. Open it with Map controller buttons."),
            Item(symbol: "bolt.circle", title: "Save and load from your controller",
                 detail: "Give Save state or Load state to a button, a d-pad direction or a firm push of a stick. In the 3D guide, tap it and choose Shortcuts."),
            Item(symbol: "gobackward", title: "Rewind with your controller",
                 detail: "Hold L2 + R2 and pick the moment to go back to on a timeline, save states included. Choose other buttons in Settings › Controller."),
            Item(symbol: "dpad", title: "Settings with your controller",
                 detail: "Move through Texel's settings with the d-pad and change them without touching the screen."),
            Item(symbol: "cable.connector", title: "Trade with yourself",
                 detail: "Link cable for Game Boy, Game Boy Color and Game Boy Advance: two of your games run at once and trade with each other. Game menu › Link cable."),
            Item(symbol: "square.and.arrow.down.on.square", title: "Moving from another emulator",
                 detail: "Choose its backup folder and Texel brings over your games, saves and the save states it can load. Add games › Import from another emulator."),
            Item(symbol: "sparkles", title: "New screen effects for DS",
                 detail: "Dot matrix, LCD subpixels, DS LCD and Original colours, on both screens."),
            Item(symbol: "square.grid.3x3", title: "More from your Library",
                 detail: "Show more games per row, and select several games to delete them or change their console at once."),
            Item(symbol: "folder", title: "A Google Drive folder you can see",
                 detail: "Cloud Sync now keeps your saves in a Texel folder in My Drive, and Sync games lets you leave your games out."),
            Item(symbol: "hourglass", title: "Leave while Texel works",
                 detail: "Texture packs and imports keep going when you leave Texel, with progress on the Lock Screen."),
            Item(symbol: "flask", title: "Vita, in Texel Labs",
                 detail: "A built-in system library for Vita games that stop as they start. It's new, so tell me how it goes with your games."),
        ]
        #if TEXEL_OUTSIDE_STORE
        items.insert(contentsOf: [
            Item(symbol: "gamecontroller.fill", title: "Nintendo Switch, with everything new",
                 detail: "Texel+ keeps playing your own Switch games, and gets everything else in this update."),
            Item(symbol: "rotate.3d", title: "A Switch controller in the 3D guide",
                 detail: "Switch games get their own Pro-style controller in the 3D guide. Tap a button on it and choose which of yours presses it."),
        ], at: 0)
        #endif
        return items
    }()

    private static let key = "whatsNew.lastShownVersion"

    /// True once per version for players who already used Texel. A fresh install records the version silently.
    @MainActor
    static func shouldShow(hasGames: Bool, defaults: UserDefaults = .standard, arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        // Device and UI test launches go straight to their game or screen.
        let testHooks = ["-openGame", "-playPath", "-importInbox", "-installSystemFile", "-forceTouchPad", "-skipWhatsNew", "-showWhatsNew"]
        if arguments.contains("-showWhatsNew") { return true }
        if arguments.contains(where: testHooks.contains) { return false }
        let shown = defaults.string(forKey: key)
        if shown == version { return false }
        if shown == nil && !hasGames {
            defaults.set(version, forKey: key)
            return false
        }
        return true
    }

    static func markShown(defaults: UserDefaults = .standard) {
        defaults.set(version, forKey: key)
    }
}

struct WhatsNewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var showIdeas = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(format: "What's new in Texel %@".localized, WhatsNew.version))
                        .font(Theme.display(30))
                        .foregroundStyle(.primary)
                    Text("Here's what changed in this update.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                }
                .padding(.top, 28)

                VStack(alignment: .leading, spacing: 18) {
                    ForEach(WhatsNew.items) { item in
                        HStack(alignment: .top, spacing: 14) {
                            Image(systemName: item.symbol)
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(Theme.v)
                                .frame(width: 40, height: 40)
                                .background(Theme.v.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title.localized)
                                    .font(.system(.headline, design: .rounded))
                                    .foregroundStyle(.white)
                                Text(item.detail.localized)
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.72))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(18)
                .contentCard(cornerRadius: 22)

                // Feature ideas: what players vote for decides what comes next (Settings › Help and feedback has it too).
                Button { showIdeas = true } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "lightbulb.max")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Theme.v)
                            .frame(width: 40, height: 40)
                            .background(Theme.v.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Have an idea for Texel?")
                                .font(.system(.headline, design: .rounded))
                                .foregroundStyle(.white)
                            Text("Vote for what comes next, or suggest a feature of your own.")
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.72))
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Suggest a feature")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.v)
                                .padding(.top, 2)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.forward").foregroundStyle(.white.opacity(0.4))
                    }
                    .padding(18)
                    .contentCard(cornerRadius: 22)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("whatsNew.suggestFeature")

                #if !TEXEL_OUTSIDE_STORE
                WhatsNewTips()
                #endif
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 12)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        // The button sits in its own bar below the list, so the list scrolls up to it and never under it.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button {
                WhatsNew.markShown()
                dismiss()
            } label: {
                Text("Continue")
                    .font(.system(.headline, design: .rounded))
                    .foregroundStyle(Theme.onAccent)
                    .frame(maxWidth: 420, minHeight: 52)
                    .background(Theme.brand, in: Capsule())
            }
            .accessibilityIdentifier("whatsNew.continue")
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity)
            .background(Theme.graphite)
            .overlay(alignment: .top) {
                LinearGradient(colors: [Theme.graphite.opacity(0), Theme.graphite], startPoint: .top, endPoint: .bottom)
                    .frame(height: 24)
                    .offset(y: -24)
                    .allowsHitTesting(false)
            }
        }
        .background(Theme.graphite.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showIdeas) { Group {
            NavigationStack {
                IdeasView()
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { showIdeas = false } } }
            }
        }.texelEnvironment() }
        .onDisappear { WhatsNew.markShown() }
        // A or B is Continue; B closes Feature ideas when that is open over it.
        .onAppear {
            TexelObjects.shared?.pad.push("whats-new") { command in
                if showIdeas {
                    if command == .back { showIdeas = false }
                } else if command == .confirm || command == .back {
                    WhatsNew.markShown()
                    dismiss()
                }
            }
        }
        .onDisappear { TexelObjects.shared?.pad.pop("whats-new") }
    }
}


/// Tips, once per version under the changes: optional, never next to Texel Pro's plans (App Review read tips beside
/// the plans as subscription prices in another app), and never in the way of Continue. If the tips can't load, it
/// says so and offers Try again instead of an empty space.
private struct WhatsNewTips: View {
    @Environment(ProStore.self) private var store
    /// The thank-you (or a problem) shows only for a tip bought here, not for an older purchase's message.
    @State private var triedHere = false
    @State private var reloading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.rose)
                    .frame(width: 40, height: 40)
                    .background(Theme.rose.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Enjoying Texel?")
                        .font(.system(.headline, design: .rounded))
                        .foregroundStyle(.white)
                    Text("Tips help keep Texel improving. They don't unlock anything.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.72))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if store.tips.isEmpty {
                HStack {
                    if store.didLoad && !reloading {
                        Text("Tips aren't available right now.").font(.footnote).foregroundStyle(.white.opacity(0.7))
                        Spacer()
                        Button("Try again") {
                            reloading = true
                            Task {
                                await store.loadProducts()
                                reloading = false
                            }
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.v)
                    } else {
                        ProgressView().tint(.white)
                        Text("Loading").font(.footnote).foregroundStyle(.white.opacity(0.7))
                    }
                }
                .frame(minHeight: 44)
            } else {
                HStack(spacing: 10) {
                    ForEach(store.tips, id: \.id) { tip in
                        Button {
                            triedHere = true
                            Task { await store.purchase(tip) }
                        } label: {
                            VStack(spacing: 4) {
                                Text(tip.displayName)
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.75))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                                if store.purchasing == tip.id {
                                    ProgressView().tint(.white)
                                } else {
                                    Text(tip.displayPrice)
                                        .font(.system(.headline, design: .rounded))
                                        .foregroundStyle(.white)
                                        .monospacedDigit()
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 58)
                            .background(Theme.v.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.v.opacity(0.35)))
                        }
                        .buttonStyle(.plain)
                        .disabled(store.purchasing != nil)
                        .accessibilityLabel("\(tip.displayName), \(tip.displayPrice)")
                    }
                }
            }
            if triedHere, let message = store.message {
                Text(message.localized)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.v)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .contentCard(cornerRadius: 22)
        .accessibilityIdentifier("whatsNew.tips")
    }
}
