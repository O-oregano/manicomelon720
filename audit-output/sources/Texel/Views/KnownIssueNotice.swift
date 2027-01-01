import SwiftUI

/// On a game's page, under Play: what players reported about this game, from `KnownIssueStore`. Information only:
/// Play still works, and the ✕ hides it for this game until the problem changes.
struct KnownIssueNotice: View {
    let game: Game
    @Environment(LibraryStore.self) private var library
    @State private var store = KnownIssueStore.shared

    var body: some View {
        if let issue = store.issue(for: game, file: library.fileURL(for: game)), !store.isDismissed(issue) {
            KnownIssueCard(issue: issue, names: store.list.deviceNames) {
                withAnimation(.snappy) { store.dismiss(issue) }
            }
            .transition(.opacity)
        }
    }
}

/// The notice itself, shared by the game page and the start of play.
struct KnownIssueCard: View {
    let issue: KnownIssue
    let names: [String: String]
    var compact = false
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.bubble.fill")
                .font(.system(size: compact ? 17 : 20))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(issue.problem.title.localized)
                    .font(compact ? .subheadline.weight(.semibold) : .system(.headline, design: .rounded))
                Text(detail)
                    .font(compact ? .caption : .subheadline)
                    .foregroundStyle(.white.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(.white.opacity(0.12), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, -10)
            .padding(.trailing, -10)
            .accessibilityLabel(compact ? "Close" : "Hide this notice")
        }
        .foregroundStyle(.white)
        .padding(compact ? 12 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCard(cornerRadius: compact ? 16 : 18)
        .accessibilityElement(children: .contain)
    }

    private var detail: String {
        let devices = issue.reportedDevices(names: names, thisModel: DiagnosticReport.modelIdentifier)
        guard !devices.names.isEmpty else {
            return "Players reported it. We have their reports and are looking into it. You can still play.".localized
        }
        let list = ListFormatter.localizedString(byJoining: devices.names)
        if devices.includesThisModel {
            return String(format: "Reported on %@, including your model. We have the reports and are looking into it.".localized, list)
        }
        return String(format: "Reported on %@. No reports from your model so far. We have the reports and are looking into it.".localized, list)
    }
}

/// At the start of play, for players who start a game from the library without its page: the same notice, small, at
/// the top, for a few seconds. Once per game each time the list changes, never after the player hid it on the page,
/// and it never pauses or covers the controls.
struct KnownIssueStartBanner: View {
    let game: Game
    let running: Bool
    @Environment(LibraryStore.self) private var library
    @State private var store = KnownIssueStore.shared
    @State private var shown: KnownIssue?

    var body: some View {
        Group {
            if let shown {
                KnownIssueCard(issue: shown, names: store.list.deviceNames, compact: true) {
                    withAnimation(.snappy) { self.shown = nil }
                }
                .frame(maxWidth: 420)
                .padding(.horizontal, 16)
                // Below the player's rewind and menu buttons.
                .padding(.top, 60)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .task(id: running) {
            guard running, let issue = store.issue(for: game, file: library.fileURL(for: game)),
                  store.shouldShowAtStart(issue) else { return }
            store.markShownAtStart(issue)
            withAnimation(.snappy) { shown = issue }
            try? await Task.sleep(for: .seconds(8))
            withAnimation(.snappy) { shown = nil }
        }
    }
}
