import StoreKit
import SwiftUI

struct PaywallView: View {
    var highlight: ProFeature?
    @Environment(ProStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 48
    #if TEXEL_OUTSIDE_STORE
    @State private var showLicense = false
    #else
    @State private var selectedPlan = Plan.yearly
    @State private var reloading = false
    @State private var restoring = false
    #endif
    @State private var compareFree = false
    @Environment(ControllerManager.self) private var pad
    @Environment(\.layoutDirection) private var layoutDirection
    /// Where the controller is: the plans, the purchase button, or one of the links beside it (Restore, Terms, Privacy).
    @State private var padSpot = PadSpot.plans
    /// The ring shows once the controller is used here.
    @State private var padUsed = false

    private enum PadSpot { case plans, purchase, restore, terms, privacy }

    #if !TEXEL_OUTSIDE_STORE
    private enum Plan: String, CaseIterable {
        case yearly = "Yearly"
        case monthly = "Monthly"
        case lifetime = "Lifetime"
    }

    private func payment(for plan: Plan) -> String {
        switch plan {
        case .yearly: store.trialLength.map { String(format: "%@, then yearly".localized, $0) } ?? "Renews yearly".localized
        case .monthly: "Renews monthly".localized
        case .lifetime: "One-time purchase".localized
        }
    }
    #endif

    private var features: [ProFeature] {
        guard let highlight else { return ProFeature.listed }
        return [highlight] + ProFeature.listed.filter { $0 != highlight }
    }

    #if !TEXEL_OUTSIDE_STORE
    private func product(for plan: Plan) -> Product? {
        switch plan {
        case .yearly: store.yearly
        case .monthly: store.monthly
        case .lifetime: store.lifetime
        }
    }

    private var availablePlan: Plan {
        if product(for: selectedPlan) != nil { return selectedPlan }
        return Plan.allCases.first { product(for: $0) != nil } ?? selectedPlan
    }

    private var busy: Bool { store.purchasing != nil || restoring || reloading }
    #endif

    var body: some View {
        ZStack(alignment: .topTrailing) {
            LinearGradient(colors: [Color(hex: 0x22203F), Color(hex: 0x111522), Theme.graphite],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    hero
                    if !store.isPro {
                        #if TEXEL_OUTSIDE_STORE
                        outsideLicenseBanner
                        #else
                        plans
                        #endif
                        // At accessibility sizes the bar would cover most of the screen, so it scrolls with the rest.
                        if typeSize.isAccessibilitySize { purchaseBar }
                    }
                    if let message = store.message {
                        Text(message.localized)
                            .font(.callout)
                            .foregroundStyle(Theme.wafer)
                            .accessibilityIdentifier("purchaseStatus")
                    }
                    RewindDemo()
                    benefits
                    if store.isPro { purchaseLinks }
                }
                .frame(maxWidth: columnWidth, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 28)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
            }
            // The purchase button stays on screen with Restore, Terms and Privacy on one line beside it, so the
            // features start right under the plans.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !store.isPro && !typeSize.isAccessibilitySize {
                    purchaseBar
                        .frame(maxWidth: columnWidth)
                        .padding(.horizontal, 24)
                        .padding(.top, 12)
                        .padding(.bottom, 4)
                        .frame(maxWidth: .infinity)
                        .background {
                            Rectangle().fill(Color(hex: 0x0C0F1A).opacity(0.86)).background(.ultraThinMaterial)
                                .overlay(alignment: .top) { Divider().overlay(.white.opacity(0.08)) }
                                .ignoresSafeArea()
                        }
                }
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .background(.ultraThinMaterial, in: Circle())
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .padding(8)
        }
        .foregroundStyle(Theme.wafer)
        .preferredColorScheme(.dark)
        .onAppear {
            store.message = nil
            pad.push("paywall", handlePad)
        }
        .onDisappear { pad.pop("paywall") }
        #if TEXEL_OUTSIDE_STORE
        .sheet(isPresented: $showLicense) {
            Group {
                NavigationStack {
                    LicenseView()
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { showLicense = false }
                            }
                        }
                }
            }.texelEnvironment()
        }
        #endif
        // On a Mac the paywall fills the Texel window, with a wider column.
        .fillsWindowOnMac()
    }

    /// Left and right choose the plan and A starts the purchase (the App Store's own sheet still asks to confirm it). Down
    /// goes to the purchase button and then to the links beside it, where left and right move between Restore Purchases,
    /// Terms of Use and Privacy Policy and A opens one. B closes the paywall.
    private func handlePad(_ command: PadCommand) {
        padUsed = true
        let links: [PadSpot] = (store.isPro ? [] : [.restore]) + [.terms] + (ProStore.privacyURL != nil ? [.privacy] : [])
        let rows: [[PadSpot]] = store.isPro ? [links] : [[.plans], [.purchase], links]
        if !rows.joined().contains(padSpot) { padSpot = rows[0][0] }
        let row = rows.firstIndex { $0.contains(padSpot) } ?? 0
        switch command {
        case .back: dismiss()
        #if TEXEL_OUTSIDE_STORE
        case .confirm:
            guard !store.isPro else { return }
            if let buy = LicenseConfig.buyURL {
                openURL(buy)
            } else if LicenseConfig.available {
                showLicense = true
            }
        #else
        case .up, .down:
            let target = row + (command == .down ? 1 : -1)
            guard rows.indices.contains(target) else { return }
            padSpot = rows[target].first(where: { $0 == .restore || $0 == .terms }) ?? rows[target][0]
        case .left, .right:
            // The links run the other way in right-to-left languages, as their line does.
            let forward = (command == .right) != (layoutDirection == .rightToLeft)
            if padSpot == .plans || padSpot == .purchase {
                guard !store.isPro, !busy else { return }
                let offered = Plan.allCases.filter { product(for: $0) != nil }
                guard let index = offered.firstIndex(of: availablePlan) else { return }
                selectedPlan = offered[min(max(index + (command == .right ? 1 : -1), 0), offered.count - 1)]
            } else if let index = rows[row].firstIndex(of: padSpot) {
                padSpot = rows[row][min(max(index + (forward ? 1 : -1), 0), rows[row].count - 1)]
            }
        case .confirm:
            switch padSpot {
            case .plans, .purchase:
                guard !store.isPro, !busy, let product = product(for: availablePlan) else { return }
                Task { await store.purchase(product) }
            case .restore:
                guard !busy else { return }
                Task {
                    restoring = true
                    await store.restore()
                    restoring = false
                }
            case .terms: openURL(ProStore.termsURL)
            case .privacy: if let privacy = ProStore.privacyURL { openURL(privacy) }
            }
        #endif
        default: break
        }
    }

    private func padFocused(_ spot: PadSpot) -> Bool { padUsed && pad.isConnected && padSpot == spot }

    /// The content column: phone width, wider when the paywall fills a Mac window.
    private var columnWidth: CGFloat { MacSupport.isMac ? 720 : 520 }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: -7) {
                    Text("Texel")
                    Text("Pro").foregroundStyle(Theme.v)
                }
                .font(.system(size: titleSize, weight: .bold, design: .rounded))
                .tracking(-1.8)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Texel Pro")
                .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if !typeSize.isAccessibilitySize {
                    TexelMark()
                        .frame(width: 126, height: 126)
                        .background { isometricGrid }
                        .padding(.trailing, 21)
                }
            }
            if store.isPro {
                Label("Pro is active", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(Theme.v)
            } else {
                Text("Rewind gameplay, keep more saves, and set up your controls for each game.")
                    .font(.body)
                    .foregroundStyle(Theme.wafer.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
            macNote
        }
    }

    /// The Mac version is coming with the same purchase: one more reason to buy, and an answer players keep asking for.
    private var macNote: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "macbook.and.iphone")
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.v)
                .accessibilityHidden(true)
            Text("Texel for Mac is on its way, and Pro includes it: one purchase for iPhone, iPad and Mac, with your saves in sync.")
                .font(.subheadline)
                .foregroundStyle(Theme.wafer.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The grid follows the same isometric axes as the five tiles in the app icon.
    private var isometricGrid: some View {
        Canvas { context, size in
            var lines = Path()
            for x in stride(from: -size.width * 2, through: size.width * 3, by: 23) {
                for slope: CGFloat in [-0.67, 0.67] {
                    lines.move(to: CGPoint(x: x, y: size.height))
                    lines.addLine(to: CGPoint(x: x + size.height / slope, y: 0))
                }
            }
            context.stroke(lines, with: .color(Theme.v.opacity(0.26)), lineWidth: 0.7)
        }
        .mask(RadialGradient(colors: [.white, .clear], center: .center, startRadius: 16, endRadius: 108))
        .padding(-23)
        .accessibilityHidden(true)
    }

    #if TEXEL_OUTSIDE_STORE
    /// Outside the App Store, Texel Pro is unlocked via a website license key or Patreon rather than Apple IAP.
    private var outsideLicenseBanner: some View {
        let primaryShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let secondaryShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            if let buy = LicenseConfig.buyURL {
                Button { openURL(buy) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "star.circle.fill")
                            .font(.title2)
                            .foregroundStyle(Theme.v)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Buy a license")
                                .font(.headline)
                                .foregroundStyle(.white)
                            Text("Monthly, yearly or lifetime")
                                .font(.subheadline)
                                .foregroundStyle(Theme.wafer.opacity(0.76))
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.up.forward")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Theme.v)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(primaryShape.fill(Theme.v.opacity(0.11)))
                    .overlay { primaryShape.strokeBorder(Theme.v, lineWidth: 1.5) }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("paywall.outsideBuyBanner")
            }
            if LicenseConfig.available {
                Button { showLicense = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "key.fill")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Theme.v)
                            .frame(width: 24)
                            .accessibilityHidden(true)
                        Text("Enter license key")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.wafer)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.wafer.opacity(0.5))
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(secondaryShape.fill(.white.opacity(0.04)))
                    .overlay { secondaryShape.strokeBorder(.white.opacity(0.16), lineWidth: 1) }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("paywall.enterLicense")

                Button { openURL(LicenseConfig.redeemURL) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Theme.v)
                            .frame(width: 24)
                            .accessibilityHidden(true)
                        Text("Bought Pro on the App Store? Get a key")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.wafer)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.up.forward")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.wafer.opacity(0.5))
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(secondaryShape.fill(.white.opacity(0.04)))
                    .overlay { secondaryShape.strokeBorder(.white.opacity(0.16), lineWidth: 1) }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("paywall.redeemAppleOrder")
            }
        }
    }

    private var purchaseBar: some View {
        VStack(spacing: 6) {
            if let buy = LicenseConfig.buyURL {
                Button { openURL(buy) } label: {
                    HStack(spacing: 8) {
                        Text("Buy a license")
                            .font(.headline)
                        Image(systemName: pad.isConnected ? pad.confirmSymbol : "arrow.up.forward")
                            .font(.body.weight(.semibold))
                    }
                    .foregroundStyle(Theme.graphite)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Theme.v, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("paywall.buyLicense")
            }
            purchaseLinks
        }
    }
    #else
    private var plans: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Three cards share the width only while their names and prices fit on one line: from the
            // second-largest standard text size they stack, instead of cutting "Monthly" to "Mont…" and breaking
            // "$14.99" over two lines (HIG typography.md › Supporting Dynamic Type: "consider using a stacked layout").
            let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                ForEach(Plan.allCases, id: \.self) { plan in
                    planChoice(plan)
                }
            }
            priceNotes
        }
    }

    /// The purchase button, the renewal note when Monthly is chosen, and the links Apple asks for next to it.
    private var purchaseBar: some View {
        VStack(spacing: 6) {
            if let renewal {
                Text(renewal)
                    .font(.caption).foregroundStyle(Theme.wafer.opacity(0.7))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let product = product(for: availablePlan) {
                Button {
                    Task { await store.purchase(product) }
                } label: { purchaseLabel }
                .buttonStyle(.plain)
                .focusRing(padFocused(.purchase), cornerRadius: 15, lift: 1.01)
                .disabled(busy)
                .accessibilityHint(purchaseHint(product))
            } else if Self.layoutPreview {
                purchaseLabel
            }
            purchaseLinks
        }
    }

    private var purchaseLabel: some View {
        HStack(spacing: 8) {
            if store.purchasing != nil { ProgressView().tint(Theme.graphite) }
            Text(purchaseTitle)
                .font(.headline)
            if pad.isConnected {
                Image(systemName: pad.confirmSymbol).font(.body.weight(.semibold))
            } else {
                Image(systemName: "arrow.forward").font(.body.weight(.semibold))
            }
        }
        .foregroundStyle(Theme.graphite)
        .frame(maxWidth: .infinity, minHeight: 52)
        .background(Theme.v, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private var purchaseTitle: String {
        switch availablePlan {
        case .yearly: store.trialLength != nil ? "Start free trial".localized : "Subscribe yearly".localized
        case .monthly: "Subscribe monthly".localized
        case .lifetime: "Unlock Lifetime".localized
        }
    }

    /// What a subscription costs after the free days and how to cancel it, next to the button (App Review 3.1.2).
    private var renewal: String? {
        switch availablePlan {
        case .yearly:
            let price = store.yearly?.displayPrice ?? ""
            if let trial = store.trialLength {
                return String(format: "%@, then %@ a year. Renews automatically until you cancel. Cancel in your Apple Account subscription settings at least 24 hours before the trial or the year ends.".localized, trial, price)
            }
            return String(format: "%@ a year. Renews automatically. Cancel in your Apple Account subscription settings at least 24 hours before the year ends.".localized, price)
        case .monthly:
            return "Monthly renews automatically. Cancel in your Apple Account subscription settings at least 24 hours before the period ends.".localized
        case .lifetime:
            return nil
        }
    }

    private func purchaseHint(_ product: Product) -> String {
        switch availablePlan {
        case .yearly:
            if let trial = store.trialLength {
                return String(format: "Starts Texel Pro Yearly: %@, then %@ a year.".localized, trial, product.displayPrice)
            }
            return String(format: "Buy Texel Pro Yearly for %@ a year.".localized, product.displayPrice)
        case .monthly: return String(format: "Buy Texel Pro Monthly for %@ a month.".localized, product.displayPrice)
        case .lifetime: return String(format: "Buy Texel Pro Lifetime for %@.".localized, product.displayPrice)
        }
    }

    /// Test hook: `-paywallLayout` draws the purchase button without products (simulator runs have no StoreKit).
    #if DEBUG
    private static let layoutPreview = ProcessInfo.processInfo.arguments.contains("-paywallLayout")
    #else
    private static let layoutPreview = false
    #endif

    private var priceNotes: some View {
        Group {
            if store.didLoad && Plan.allCases.contains(where: { product(for: $0) == nil }) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Some prices are unavailable from the App Store.").font(.footnote)
                    Button("Reload prices") {
                        Task {
                            reloading = true
                            await store.loadProducts()
                            reloading = false
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.v)
                    .frame(minHeight: 44)
                    .disabled(busy)
                }
            }
        }
    }

    private func planChoice(_ plan: Plan) -> some View {
        let product = product(for: plan)
        let selected = product != nil && availablePlan == plan
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return Button { selectedPlan = plan } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    // Three plans share the width: names stay on one line ("Monthly", not "Month-ly").
                    Text(plan.rawValue.localized).font(.subheadline.weight(.semibold))
                        // "De por vida" (Spanish) was cut to "De por v…" at 0.7 on an iPhone.
                        .lineLimit(1).minimumScaleFactor(0.55)
                    Spacer(minLength: 2)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Theme.v : .white.opacity(0.35))
                        .accessibilityHidden(true)
                }
                if let product {
                    Text(product.displayPrice)
                        .font(.title2.weight(.bold).monospacedDigit())
                        // On the folded iPhone Duo's cover screen "$14.99" broke into "$14.9" and "9": a price shrinks
                        // to fit its card instead.
                        .lineLimit(1).minimumScaleFactor(0.6)
                } else if !store.didLoad || reloading {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading price")
                } else {
                    Text("Unavailable").font(.subheadline)
                }
                Text(payment(for: plan)).font(.footnote).foregroundStyle(Theme.wafer.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(14)
            .background(shape.fill(selected ? Theme.v.opacity(0.09) : .white.opacity(0.035)))
            .overlay { shape.strokeBorder(selected ? Theme.v : .white.opacity(0.17), lineWidth: selected ? 1.7 : 1) }
            .focusRing(selected && padFocused(.plans), cornerRadius: 16)
        }
        .buttonStyle(.plain)
        .disabled(product == nil || busy)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("plan-\(plan.rawValue)")
    }
    #endif

    private var benefits: some View {
        VStack(alignment: .leading, spacing: 0) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                Text("Pro features")
                    .font(.title2.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                if !typeSize.isAccessibilitySize { Spacer() }
                Button(compareFree ? "Hide comparison" : "Compare Free") { compareFree.toggle() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.v)
                    .frame(minHeight: 44)
            }
            ForEach(features) { feature in
                Divider().overlay(.white.opacity(0.09))
                HStack(alignment: .top, spacing: 13) {
                    Image(systemName: feature.symbol)
                        .font(.body.weight(.medium))
                        .foregroundStyle(feature == highlight ? Theme.v : Color(hex: 0xB3B1F4))
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(feature.title.localized).font(.headline)
                        Text(feature.pro.localized).font(.subheadline).foregroundStyle(Theme.wafer.opacity(0.76))
                        if compareFree {
                            Text("Free · \(feature.free.localized)").font(.footnote).foregroundStyle(Theme.v)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 12)
                .accessibilityElement(children: .combine)
            }
            if compareFree {
                Text("Every system, game import, cover art and controller support are included with Free.")
                    .font(.footnote).foregroundStyle(Theme.wafer.opacity(0.75))
                    .padding(.top, 8)
            }
        }
    }

    private var purchaseLinks: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) { links(short: false) }.font(.footnote.weight(.semibold))
            HStack(spacing: 0) { links(short: false) }.font(.caption.weight(.semibold))
            HStack(spacing: 0) { links(short: true) }.font(.caption.weight(.semibold))
            VStack(alignment: .leading, spacing: 0) { links(short: false) }.font(.footnote.weight(.semibold))
        }
        .frame(maxWidth: .infinity)
        .tint(Theme.v)
    }

    private var dot: some View {
        Text("·").foregroundStyle(Theme.wafer.opacity(0.4)).padding(.horizontal, 7).accessibilityHidden(true)
    }

    @ViewBuilder private func links(short: Bool) -> some View {
        #if TEXEL_OUTSIDE_STORE
        if LicenseConfig.available {
            Button(store.isPro ? "License key" : (short ? "License key" : "Enter license key")) {
                showLicense = true
            }
            .frame(minHeight: 44)
            .accessibilityIdentifier("paywall.licenseLink")
            dot
        }
        Link("Terms of Use", destination: ProStore.termsURL).frame(minHeight: 44)
        if let privacy = ProStore.privacyURL {
            dot
            Link(short ? "Privacy" : "Privacy Policy", destination: privacy)
                .frame(minHeight: 44)
                .accessibilityLabel("Privacy Policy")
        }
        #else
        if !store.isPro {
            Button {
                Task {
                    restoring = true
                    await store.restore()
                    restoring = false
                }
            } label: {
                HStack {
                    if restoring { ProgressView().controlSize(.small) }
                    Text(short ? "Restore" : "Restore Purchases")
                }
                .frame(minHeight: 44)
            }
            .disabled(busy)
            .padLinkRing(padFocused(.restore))
            .accessibilityLabel("Restore Purchases")
            dot
        }
        Link("Terms of Use", destination: ProStore.termsURL).frame(minHeight: 44).padLinkRing(padFocused(.terms))
        if let privacy = ProStore.privacyURL {
            dot
            Link(short ? "Privacy" : "Privacy Policy", destination: privacy)
                .frame(minHeight: 44)
                .padLinkRing(padFocused(.privacy))
                .accessibilityLabel("Privacy Policy")
        }
        #endif
    }
}

private extension View {
    /// The controller's ring round one of the paywall's text links.
    func padLinkRing(_ focused: Bool) -> some View {
        padding(.horizontal, 6).focusRing(focused, cornerRadius: 10, lift: 1.02).padding(.horizontal, -6)
    }
}

#if !TEXEL_OUTSIDE_STORE
/// Three optional tips, shown in Settings. They unlock nothing.
struct TipJarSection: View {
    @Environment(ProStore.self) private var store
    @State private var reloading = false

    var body: some View {
        Section {
            if store.tips.isEmpty {
                Text(store.didLoad && !reloading ? "Tips aren't available right now." : "Loading")
                    .foregroundStyle(.secondary)
                // A section that only says the tips didn't load is a dead end, for players and for App Review.
                if store.didLoad, !reloading {
                    Button("Try again") {
                        Task {
                            reloading = true
                            await store.loadProducts()
                            reloading = false
                        }
                    }
                    .accessibilityIdentifier("tips.retry")
                }
            }
            ForEach(store.tips, id: \.id) { tip in
                Button {
                    Task { await store.purchase(tip) }
                } label: {
                    HStack {
                        Text(tip.displayName)
                        Spacer()
                        if store.purchasing == tip.id { ProgressView() } else { Text(tip.displayPrice).foregroundStyle(.secondary) }
                    }
                }
                .disabled(store.purchasing != nil)
            }
            if let message = store.message { Text(message.localized).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("Tip jar")
        } footer: {
            Text("Tips support development. They don't unlock anything.")
        }
    }
}
#endif
