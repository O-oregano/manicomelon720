import SwiftUI

/// Picks the game the link cable goes to (`LinkCable`): the player's other Game Boy (Color) or Game Boy Advance games.
struct LinkCablePicker: View {
    let game: Game
    let partners: [Game]
    let choose: (Game) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(ControllerManager.self) private var pad
    /// The controller's row; nil until the controller moves.
    @State private var padRow: Int?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(partners.enumerated()), id: \.element.id) { index, partner in
                        Button { choose(partner) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(partner.displayTitle)
                                    Text(partner.system.name).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "cable.connector").foregroundStyle(.secondary)
                            }
                        }
                        .listRowBackground(padRow == index ? Theme.brand.opacity(0.3) : nil)
                        .accessibilityIdentifier("link.partner.\(index)")
                    }
                } footer: {
                    if partners.isEmpty {
                        Text((game.system == .gba
                              ? "Add another Game Boy Advance game to your library to link with it."
                              : "Add another Game Boy or Game Boy Color game to your library to link with it.").localized)
                    } else {
                        Text("Both games run at once, each with its own in-game save. Switch between them with the Game 1 / Game 2 button, and go to the Cable Club in each to trade.")
                    }
                }
            }
            .navigationTitle("Link cable")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .onAppear { pad.push("link-cable", handlePad) }
        .onDisappear { pad.pop("link-cable") }
    }

    /// Up and down move between the games, A links the chosen one, B closes the list.
    private func handlePad(_ command: PadCommand) {
        switch command {
        case .back: dismiss()
        case .up: padRow = max((padRow ?? 1) - 1, 0)
        case .down: padRow = min((padRow ?? -1) + 1, partners.count - 1)
        case .confirm:
            guard let padRow, partners.indices.contains(padRow) else { return }
            choose(partners[padRow])
        default: break
        }
    }
}
