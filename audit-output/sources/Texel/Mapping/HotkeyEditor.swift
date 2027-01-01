import SwiftUI

// Setting the controller shortcuts (Save state, Load state): a section for the mapping editors and the card that waits
// for a button, or two pressed together.

/// The Shortcuts section of a mapping editor: one row per shortcut, with the button that runs it.
struct HotkeySection: View {
    let profile: MappingProfile
    /// Names a controller button; the default uses the neutral names (A, B, L1…).
    var label: ((HotkeyButton) -> String)? = nil
    /// The row lit by the controller (the pause menu's own focus), if any.
    var focused: HotkeyAction? = nil
    @Binding var capturing: HotkeyAction?

    var body: some View {
        Section {
            ForEach(HotkeyAction.allCases) { action in
                let binding = profile.hotkey(for: action)
                let value = binding.map { label.map($0.title) ?? $0.shortTitle } ?? "Off".localized
                Button { capturing = action } label: {
                    HStack {
                        Label(action.title.localized, systemImage: action.symbol).foregroundStyle(.primary)
                        Spacer()
                        Text(value).foregroundStyle(.secondary)
                        Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(action.title.localized)
                .accessibilityValue(value)
                .accessibilityIdentifier("hotkey.\(action.rawValue)")
                .listRowBackground(focused == action ? Theme.brand.opacity(0.16) : nil)
                .id("hotkey.\(action.rawValue)")
            }
        } header: {
            Text("Shortcuts")
        } footer: {
            Text("A controller button, or two pressed together, that saves or loads without opening the menu. A button used alone for a shortcut no longer reaches the game. Loading is off in hardcore mode.")
        }
    }
}

/// The card that waits for the shortcut's button: press one, or two together, on the controller, or choose here.
struct HotkeyCaptureCard: View {
    enum Outcome { case set(HotkeyBinding), remove, cancel }

    let action: HotkeyAction
    let profile: MappingProfile
    var label: ((HotkeyButton) -> String)? = nil
    let finish: (Outcome) -> Void

    @Environment(ControllerManager.self) private var pad
    @State private var capture = HotkeyCapture()
    /// Buttons ticked by touch, in order.
    @State private var picked: [HotkeyButton] = []
    @State private var lastActivity = Date()
    private let clock = Timer.publish(every: 1.0 / 30, on: .main, in: .common).autoconnect()
    /// With nothing pressed or touched for this long, the card closes.
    private static let timeout: TimeInterval = 12

    private func name(_ source: HotkeyButton) -> String { label?(source) ?? source.title.localized }

    /// The buttons, d-pad arms and firmly pushed stick directions down on the controller.
    private var held: Set<HotkeyButton> {
        guard let gamepad = pad.boundExtendedGamepad else { return [] }
        let buttons = PadSource.allCases.filter { $0.isPressed(on: gamepad) }.map(HotkeyButton.init)
        return Set(buttons).union(HotkeyButton.arms(x: gamepad.dpad.xAxis.value, y: gamepad.dpad.yAxis.value))
            .union(HotkeyButton.stickArms(.left, x: gamepad.leftThumbstick.xAxis.value, y: gamepad.leftThumbstick.yAxis.value))
            .union(HotkeyButton.stickArms(.right, x: gamepad.rightThumbstick.xAxis.value, y: gamepad.rightThumbstick.yAxis.value))
    }

    /// What the buttons shown would replace or take from the game.
    private var warning: String? {
        guard let binding = HotkeyBinding(capture.buttons.isEmpty ? picked : capture.buttons) else { return nil }
        if let other = HotkeyAction.allCases.first(where: { $0 != action && profile.hotkey(for: $0)?.clashes(with: binding) == true }) {
            return String(format: "This replaces the shortcut for %@.".localized, other.title.localized)
        }
        if !binding.isCombination, let button = profile.gameButton(for: binding.buttons[0]) {
            return String(format: "The game no longer gets this button (%@).".localized, profile.system.padButtonName(button).localized)
        }
        if !binding.isCombination, binding.buttons[0].stick != nil {
            return "Push the stick all the way to run it. The game no longer gets this direction of the stick.".localized
        }
        return nil
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea().onTapGesture { finish(.cancel) }
            VStack(spacing: 12) {
                Image(systemName: action.symbol).font(.system(size: 28)).foregroundStyle(Theme.v)
                Text(verbatim: String(format: "Press a button, or two together, for %@".localized, action.title.localized))
                    .font(Theme.display(17, weight: .semibold))
                    .multilineTextAlignment(.center)
                let shown = capture.buttons.isEmpty ? picked : capture.buttons
                if !shown.isEmpty {
                    Text(verbatim: shown.map(name).joined(separator: " + "))
                        .font(.headline)
                        .foregroundStyle(Theme.v)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("hotkey.capture.chosen")
                }
                if let warning { Text(verbatim: warning).font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center) }
                Text("Or choose here, one or two:").font(.footnote).foregroundStyle(.secondary)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                        ForEach(HotkeyButton.allCases) { source in
                            let on = picked.contains(source)
                            Button { toggle(source) } label: {
                                Text(verbatim: name(source)).font(.footnote).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .tint(on ? Theme.v : nil)
                            .accessibilityAddTraits(on ? .isSelected : [])
                            .accessibilityIdentifier("hotkey.capture.\(source.rawValue)")
                        }
                    }
                }
                .frame(maxHeight: 250)
                HStack(spacing: 10) {
                    if profile.hotkey(for: action) != nil {
                        Button("Turn off", role: .destructive) { finish(.remove) }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("hotkey.capture.remove")
                    }
                    Button("Cancel", role: .cancel) { finish(.cancel) }.buttonStyle(.bordered)
                    Button("Use") { if let binding = HotkeyBinding(picked) { finish(.set(binding)) } }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(Theme.onAccent)
                        .disabled(picked.isEmpty)
                        .accessibilityIdentifier("hotkey.capture.use")
                }
            }
            .padding(20)
            .frame(maxWidth: 440)
            .glassCard(cornerRadius: 22)
            .padding(20)
        }
        .accessibilityIdentifier("hotkey.capture")
        .onAppear {
            // The button that opened the card counts only after it was let go.
            capture = HotkeyCapture(alreadyHeld: held)
            lastActivity = Date()
            // Controller presses choose the shortcut here; they don't move around the screen behind.
            pad.push("hotkey-capture") { _ in }
        }
        .onDisappear { pad.pop("hotkey-capture") }
        .onReceive(clock) { now in
            let down = held
            if !down.isEmpty { lastActivity = now }
            if let binding = capture.update(held: down) {
                finish(.set(binding))
            } else if now.timeIntervalSince(lastActivity) > Self.timeout {
                finish(.cancel)
            }
        }
    }

    private func toggle(_ source: HotkeyButton) {
        lastActivity = Date()
        if let index = picked.firstIndex(of: source) {
            picked.remove(at: index)
        } else {
            if picked.count == HotkeyBinding.maximumButtons { picked.removeFirst() }
            picked.append(source)
        }
    }
}

extension View {
    /// Shows the shortcut card over this view while `capturing` names a shortcut, and saves what was chosen.
    func hotkeyCapture(_ capturing: Binding<HotkeyAction?>, profile: MappingProfile, label: ((HotkeyButton) -> String)? = nil,
                       edit: @escaping (_ change: (inout MappingProfile) -> Void) -> Void) -> some View {
        overlay {
            if let action = capturing.wrappedValue {
                HotkeyCaptureCard(action: action, profile: profile, label: label) { outcome in
                    switch outcome {
                    case .set(let binding): edit { $0.setHotkey(binding, for: action) }
                    case .remove: edit { $0.setHotkey(nil, for: action) }
                    case .cancel: break
                    }
                    capturing.wrappedValue = nil
                }
            }
        }
    }
}

/// The shortcuts on their own page, opened from the 3D controller guide.
struct HotkeySheet: View {
    let profile: MappingProfile
    let kind: ModernControllerKind
    let edit: (_ change: (inout MappingProfile) -> Void) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var capturing: HotkeyAction? = {
        #if DEBUG
        return TestHooks.shortcutCapture
        #else
        return nil
        #endif
    }()

    /// A button by the name printed on the controller shown; a d-pad arm by its words, since an arrow alone says little.
    private func label(_ source: HotkeyButton) -> String {
        source.direction == nil ? kind.label(for: source.guideSource).localized : source.title.localized
    }

    var body: some View {
        NavigationStack {
            Form {
                HotkeySection(profile: profile, label: label, capturing: $capturing)
            }
            .navigationTitle("Shortcuts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .hotkeyCapture($capturing, profile: profile, label: label, edit: edit)
        }
    }
}
