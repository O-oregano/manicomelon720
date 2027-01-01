import SwiftUI

/// The News screen: what is new in Texel, what is being worked on, fixes and ideas from the board, newest first.
/// Opened from the bell in the library (or a notification). With a controller: up and down move through the posts and
/// what can be done in each (a poll's answers, its "Which one?" field, the link, Send a reply), A does it (a text field
/// gets the keyboard), L1 and R1 change the filter, X opens Settings › News, B closes.
struct NewsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var store = NewsStore.shared
    @State private var filter: NewsPost.Kind?
    /// The last post seen before this screen opened: those after it show "New" while it stays open.
    @State private var seenAtOpen: Int?
    @State private var showSettings = ProcessInfo.processInfo.arguments.contains("-openNewsSettings")
    @State private var showIdeas = false
    @State private var showWhatsNew = false
    @State private var showPaywall = false
    @State private var focus: NewsFocus?
    /// What the player is writing for each poll's write-in answer, by post.
    @State private var drafts: [Int: String] = [:]
    /// The poll whose "Which one?" field has the keyboard.
    @FocusState private var typing: Int?
    /// The post a reply is being written to (its sheet).
    @State private var replyTo: NewsPost?
    private static let handlerID = "news"

    private var shown: [NewsPost] {
        store.posts.filter { filter == nil || $0.kind == filter }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        filters
                        if NewsStore.pushAvailable && !store.notificationsOn && !store.optInDismissed && !store.notificationsDenied {
                            optInCard
                        }
                        content
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 32)
                }
                .onChange(of: focus) { _, focus in
                    guard let id = focus?.post else { return }
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .background { AuroraBackground(intensity: 0.45) }
            .navigationTitle("News")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel("News settings")
                        .accessibilityIdentifier("news.settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Close")
                        .accessibilityIdentifier("news.close")
                }
            }
            .navigationDestination(isPresented: $showSettings) { NewsSettingsView(showsOpenNews: false) }
            .refreshable { await store.refresh(force: true) }
        }
        .tint(.white)
        .sheet(isPresented: $showIdeas) { Group { NavigationStack { IdeasView() } }.texelEnvironment() }
        .sheet(isPresented: $showWhatsNew) { Group { WhatsNewSheet() }.texelEnvironment() }
        .sheet(isPresented: $showPaywall) { Group { PaywallView() }.texelEnvironment() }
        .sheet(item: $replyTo) { post in Group { NewsReplySheet(post: post) }.texelEnvironment() }
        .task {
            seenAtOpen = store.lastSeenID
            await store.refresh(force: true)
            if seenAtOpen == nil { seenAtOpen = store.lastSeenID }
            store.markAllSeen()
        }
        .onAppear {
            TexelObjects.shared?.pad.push(Self.handlerID, capturesMenu: true, handle)
            #if DEBUG
            // Test hook: `-openNewsReply <post id>` opens that post's reply sheet once the posts arrive (screenshots).
            let arguments = ProcessInfo.processInfo.arguments
            if let at = arguments.firstIndex(of: "-openNewsReply"), at + 1 < arguments.count, let id = Int(arguments[at + 1]) {
                Task {
                    for _ in 0..<40 where replyTo == nil {
                        if let post = store.posts.first(where: { $0.id == id && $0.takesReplies }) { replyTo = post } else {
                            try? await Task.sleep(for: .milliseconds(250))
                        }
                    }
                }
            }
            #endif
        }
        .onDisappear {
            TexelObjects.shared?.pad.pop(Self.handlerID)
            store.markAllSeen()
        }
    }

    // MARK: Parts

    private var filters: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                chip("All", selected: filter == nil) { filter = nil }
                ForEach(NewsPost.Kind.allCases) { kind in
                    chip(kind.filterTitle, selected: filter == kind) { filter = kind }
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        // The row scrolls from edge to edge, past the page's margins.
        .padding(.horizontal, -16)
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title.localized)
                .font(Theme.display(14, weight: selected ? .bold : .semibold))
                .foregroundStyle(selected ? Theme.onAccent : .white)
                .padding(.horizontal, 15).frame(height: 34)
                .background {
                    if selected { Capsule().fill(Theme.brand) } else { Capsule().fill(.white.opacity(0.1)) }
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var optInCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "bell.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .background(.white.opacity(0.16), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text("Get a notification when there's news?").font(Theme.display(16, weight: .bold))
                    Text("Only the topics you choose, never more than one every few hours. You can change it in Settings › News.")
                        .font(.footnote).foregroundStyle(.white.opacity(0.8))
                }
            }
            HStack(spacing: 10) {
                Button { Task { await store.turnOnNotifications() } } label: {
                    Text("Turn on").font(Theme.display(15, weight: .bold)).foregroundStyle(Theme.graphite)
                        .padding(.horizontal, 18).frame(height: 40).background(.white, in: Capsule())
                }
                .accessibilityIdentifier("news.optIn.on")
                Button { store.optInDismissed = true } label: {
                    Text("Not now").font(Theme.display(15, weight: .semibold))
                        .padding(.horizontal, 16).frame(height: 40)
                        .overlay(Capsule().strokeBorder(.white.opacity(0.3)))
                }
                .accessibilityIdentifier("news.optIn.notNow")
            }
            .buttonStyle(.plain)
            .padding(.leading, 46)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.08)))
    }

    @ViewBuilder
    private var content: some View {
        if store.posts.isEmpty {
            switch store.state {
            case .failed(let message):
                VStack(spacing: 12) {
                    Label { Text(verbatim: message) } icon: { Image(systemName: "wifi.exclamationmark") }
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Try again") { Task { await store.refresh(force: true) } }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("news.retry")
                }
                .frame(maxWidth: .infinity).padding(.vertical, 40)
            case .loaded:
                ContentUnavailableView("No news yet", systemImage: "bell",
                                       description: Text("Updates, what's being worked on and fixes will show up here."))
            default:
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 60)
            }
        } else if shown.isEmpty {
            Text("Nothing here yet.").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 40)
        } else {
            ForEach(shown) { post in
                NewsCard(post: post, isNew: store.isNew(post, since: seenAtOpen),
                         focus: focus?.post == post.id ? focus : nil,
                         voting: store.voting == post.id,
                         voteError: store.voteError?.post == post.id ? store.voteError?.message : nil,
                         writeInFailed: store.writeInFailed?.post == post.id,
                         draft: draftBinding(post),
                         typing: $typing,
                         vote: { choice in
                             Task {
                                 // Picking the write-in answer by touch opens its field with the keyboard.
                                 if await store.vote(post.id, choice: choice), choice == post.writeInIndex { typing = post.id }
                             }
                         },
                         sendWriteIn: { sendWriteIn(post) },
                         reply: { replyTo = post }) { open(post) }
                    .id(post.id)
            }
        }
    }

    // MARK: Written answers

    /// The "Which one?" text: what the player is typing, or what they sent before.
    private func draftBinding(_ post: NewsPost) -> Binding<String> {
        Binding {
            drafts[post.id] ?? post.myWriteIn ?? ""
        } set: { value in
            drafts[post.id] = String(value.prefix(NewsStore.writeInLimit))
        }
    }

    private func sendWriteIn(_ post: NewsPost) {
        let text = drafts[post.id] ?? post.myWriteIn ?? ""
        typing = nil
        Task {
            if await store.sendWriteIn(post.id, text: text) { drafts[post.id] = nil }
        }
    }

    // MARK: Links and the controller

    private func open(_ post: NewsPost) {
        guard let link = post.link else { return }
        switch link {
        case "ideas": showIdeas = true
        case "whatsnew": showWhatsNew = true
        case "pro": showPaywall = true
        case "vote": openURL(URL(string: "https://intrapixel.com/texel/vote")!)
        default: if let url = URL(string: link), url.scheme == "https" { openURL(url) }
        }
    }

    private func handle(_ command: PadCommand) {
        if showIdeas || showWhatsNew || showPaywall {
            if command == .back { showIdeas = false; showWhatsNew = false; showPaywall = false }
            return
        }
        if replyTo != nil {
            // The reply sheet drives its own form (`padNavigatesForms`); this is only a fallback.
            if command == .back { replyTo = nil }
            return
        }
        if showSettings {
            if command == .back { showSettings = false }
            return
        }
        if typing != nil {
            // Typing belongs to the keyboard: any controller press puts it away first, as in Settings.
            typing = nil
            if command == .back { return }
        }
        let stops = shown.flatMap { NewsFocus.stops(for: $0) }
        let place = focus.flatMap { stops.firstIndex(of: $0) }
        switch command {
        case .down: focus = stops.isEmpty ? nil : stops[min((place ?? -1) + 1, stops.count - 1)]
        case .up: focus = stops.isEmpty ? nil : stops[max((place ?? 1) - 1, 0)]
        case .previousTab, .nextTab:
            let options: [NewsPost.Kind?] = [nil] + NewsPost.Kind.allCases
            let at = options.firstIndex { $0 == filter } ?? 0
            filter = options[min(max(at + (command == .nextTab ? 1 : -1), 0), options.count - 1)]
            focus = nil
        case .confirm:
            guard let focus, let post = shown.first(where: { $0.id == focus.post }) else { return }
            activate(focus, in: post)
        case .secondary: showSettings = true
        case .back: dismiss()
        default: break
        }
    }

    /// A on a stop: what a tap on it does.
    private func activate(_ stop: NewsFocus, in post: NewsPost) {
        switch stop {
        case .card: break
        case .answer(_, let index):
            if post.closed != true, store.voting != post.id, post.myChoice != index {
                Task { await store.vote(post.id, choice: index) }
            }
        case .writeIn: typing = post.id
        case .writeInSend: sendWriteIn(post)
        case .link: open(post)
        case .reply: replyTo = post
        }
        // Voting for the write-in answer adds its field: the stops change under the ring, which stays put.
    }
}

/// Where the controller's ring is on the News screen: a post, or one thing in it that A can do.
enum NewsFocus: Hashable {
    /// A post with nothing to do in it.
    case card(Int)
    /// One of a poll's answers.
    case answer(Int, Int)
    /// A poll's "Which one?" field, and its Send button.
    case writeIn(Int)
    case writeInSend(Int)
    /// The post's link ("Read more", "See the ideas board").
    case link(Int)
    /// Send a reply.
    case reply(Int)

    var post: Int {
        switch self {
        case .card(let id), .answer(let id, _), .writeIn(let id), .writeInSend(let id), .link(let id), .reply(let id): id
        }
    }

    /// The stops of one post, top to bottom, as the card draws them.
    static func stops(for post: NewsPost) -> [NewsFocus] {
        var stops: [NewsFocus] = []
        if post.isPoll && post.closed != true {
            stops += post.counts.indices.map { .answer(post.id, $0) }
            if post.asksWhichOne { stops += [.writeIn(post.id), .writeInSend(post.id)] }
        }
        if post.link != nil { stops.append(.link(post.id)) }
        if post.takesReplies { stops.append(.reply(post.id)) }
        return stops.isEmpty ? [.card(post.id)] : stops
    }
}

/// One post: its kind, its date, "New" while unread, the title and text, and its link. A poll shows its answers; once
/// the player has answered (or the poll closed) each answer shows its share of the votes, and tapping another answer
/// changes the vote. Picking a poll's write-in answer ("Other") asks "Which one?" in a short field (1.0.10). A post that
/// takes replies ends with Send a reply, a private message to the developer.
struct NewsCard: View {
    let post: NewsPost
    let isNew: Bool
    /// The controller's ring, when it is on this post.
    var focus: NewsFocus?
    var voting = false
    var voteError: String?
    /// The last "Which one?" text didn't go through: the button says Try again.
    var writeInFailed = false
    var draft: Binding<String> = .constant("")
    var typing: FocusState<Int?>.Binding?
    var vote: ((Int) -> Void)?
    var sendWriteIn: (() -> Void)?
    var reply: (() -> Void)?
    let open: () -> Void

    private var focused: Bool { focus == .card(post.id) }

    private var tint: Color {
        switch post.kind {
        case .update: Theme.violet
        case .working: Theme.u
        case .fix: Theme.rose
        case .idea: Theme.v
        case .offer: .orange
        case .poll: Theme.u
        }
    }

    private var linkTitle: String? {
        switch post.link {
        case nil: nil
        case "ideas": "See the ideas board"
        case "vote": "Vote for games"
        case "whatsnew": "What's new"
        case "pro": "See Texel Pro"
        default: "Read more"
        }
    }

    var body: some View {
        let text = post.text(in: FeedbackAPI.appLanguage)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(post.label.localized)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(tint.mix(with: .white, by: 0.55))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(tint.opacity(0.24), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                if let date = post.date {
                    Text(date, format: .relative(presentation: .named)).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if isNew {
                    // A dot and a word, in the accent: the one thing on the card that asks to be read first.
                    Label { Text("New") } icon: { Circle().fill(Theme.v).frame(width: 6, height: 6) }
                        .labelStyle(.titleAndIcon)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.v)
                }
            }
            Text(verbatim: text.title).font(Theme.display(17, weight: .bold))
            if !text.body.isEmpty {
                Text(verbatim: text.body).font(.subheadline).foregroundStyle(.white.opacity(0.78))
            }
            if post.isPoll {
                poll.padding(.top, 6)
            }
            if linkTitle != nil || post.takesReplies {
                // The link and Send a reply side by side; stacked when the text is too large for one line.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) { actions }
                    VStack(alignment: .leading, spacing: 2) { actions }
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.1)))
        .focusRing(focused, cornerRadius: 18, lift: 1.02)
        // A poll's answers stay separate buttons for VoiceOver; other cards read as one.
        .accessibilityElement(children: post.isPoll ? .contain : .combine)
    }

    @ViewBuilder
    private var actions: some View {
        if let linkTitle {
            Button(action: open) {
                HStack(spacing: 2) {
                    Text(linkTitle.localized)
                    Image(systemName: "chevron.forward").font(.caption.weight(.bold))
                }
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Theme.v)
                .frame(minHeight: 32)
                .padding(.horizontal, focus == .link(post.id) ? 8 : 0)
                .focusRing(focus == .link(post.id), cornerRadius: 10, lift: 1.02)
            }
            .buttonStyle(.plain)
        }
        if post.takesReplies, let reply {
            Button(action: reply) {
                Label("Send a reply", systemImage: "bubble.left")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Theme.v)
                    .frame(minHeight: 32)
                    .padding(.horizontal, focus == .reply(post.id) ? 8 : 0)
                    .focusRing(focus == .reply(post.id), cornerRadius: 10, lift: 1.02)
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Only the Texel developer reads it."))
            .accessibilityIdentifier("news.reply.\(post.id)")
        }
    }

    // MARK: Poll

    private var poll: some View {
        let answers = post.options(in: FeedbackAPI.appLanguage)
        let counts = post.counts
        let total = counts.reduce(0, +)
        let showsResults = post.myChoice != nil || post.closed == true
        let open = post.closed != true
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(answers.enumerated()), id: \.offset) { index, answer in
                Button { if open && !voting && post.myChoice != index { vote?(index) } } label: {
                    answerRow(answer, share: total > 0 ? Double(counts[index]) / Double(total) : 0,
                              mine: post.myChoice == index, showsResults: showsResults)
                }
                .buttonStyle(.plain)
                // Not .disabled: that would dim the chosen answer and a closed poll's results.
                .allowsHitTesting(open && !voting && post.myChoice != index)
                .accessibilityLabel(answer)
                .accessibilityValue(showsResults ? String(format: "%lld percent".localized, percent(counts[index], of: total)) : "")
                .accessibilityAddTraits(post.myChoice == index ? .isSelected : [])
                .accessibilityIdentifier("news.poll.\(post.id).\(index)")
                .focusRing(focus == .answer(post.id, index), cornerRadius: 12, lift: 1.02)
            }
            if open && post.asksWhichOne {
                whichOne
            }
            HStack(spacing: 6) {
                Text(String(format: "%lld votes".localized, total))
                if showsResults && open {
                    Text(verbatim: "·")
                    Text("Tap another answer to change your vote")
                }
                if voting { ProgressView().controlSize(.mini) }
            }
            .font(.caption).foregroundStyle(.secondary)
            if let voteError {
                Label { Text(verbatim: voteError) } icon: { Image(systemName: "exclamationmark.circle") }
                    .font(.caption).foregroundStyle(Theme.rose)
            }
        }
    }

    /// "Which one?": what the player means by the write-in answer, sent with their vote. Only the developer sees it.
    private var whichOne: some View {
        let text = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let sent = !text.isEmpty && NewsStore.cleanWriteIn(text) == post.myWriteIn && !writeInFailed
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                field
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.2)))
                    .focusRing(focus == .writeIn(post.id), cornerRadius: 12, lift: 1.0)
                Button { sendWriteIn?() } label: {
                    Group {
                        if sent {
                            Label("Sent", systemImage: "checkmark")
                        } else if writeInFailed {
                            Text("Try again")
                        } else {
                            Text("Send")
                        }
                    }
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(sent ? Theme.v : Theme.onAccent)
                    .padding(.horizontal, 14).frame(minHeight: 44)
                    .background {
                        if !sent { Capsule().fill(Theme.brand.opacity(text.isEmpty || voting ? 0.4 : 1)) }
                    }
                    .focusRing(focus == .writeInSend(post.id), cornerRadius: 22, lift: 1.02)
                }
                .buttonStyle(.plain)
                // Not .disabled when sent: that would dim the checkmark.
                .disabled(text.isEmpty || voting)
                .allowsHitTesting(!sent)
                .accessibilityIdentifier("news.writeIn.send.\(post.id)")
            }
            Text("Only the developer sees what you write here.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var field: some View {
        let field = TextField("Which one?", text: draft)
            .font(.subheadline)
            .submitLabel(.send)
            .onSubmit { sendWriteIn?() }
            .textInputAutocapitalization(.sentences)
            .accessibilityIdentifier("news.writeIn.\(post.id)")
        if let typing {
            field.focused(typing, equals: post.id)
        } else {
            field
        }
    }

    private func answerRow(_ answer: String, share: Double, mine: Bool, showsResults: Bool) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: answer).font(.subheadline.weight(mine ? .bold : .semibold))
            if mine { Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Theme.v) }
            Spacer(minLength: 8)
            if showsResults {
                Text(verbatim: "\(Int((share * 100).rounded()))%").font(.subheadline.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .leading) {
            // The share of the votes, as a bar behind the answer, once the results are shown.
            GeometryReader { geometry in
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill((mine ? Theme.v : Color.white).opacity(mine ? 0.22 : 0.1))
                    .frame(width: showsResults ? geometry.size.width * share : 0)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(mine ? Theme.v.opacity(0.7) : .white.opacity(showsResults ? 0.1 : 0.28)))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(.easeOut(duration: 0.25), value: share)
    }

    private func percent(_ count: Int, of total: Int) -> Int {
        total > 0 ? Int((Double(count) / Double(total) * 100).rounded()) : 0
    }
}

/// The bell in the library's toolbar, with the number of new posts.
struct NewsBell: View {
    let unread: Int

    var body: some View {
        Image(systemName: "bell")
            .overlay(alignment: .topTrailing) {
                if unread > 0 {
                    Text(verbatim: unread > 9 ? "9+" : "\(unread)")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 16, minHeight: 16)
                        // The system's red, like the badge iOS draws on the bell in a toolbar, so every bell's count
                        // looks the same (Hernan, 15 Dec 2026).
                        .background(.red, in: Capsule())
                        .offset(x: 8, y: -7)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityLabel(unread > 0 ? String(format: "News, %lld new".localized, unread) : "News".localized)
    }
}
