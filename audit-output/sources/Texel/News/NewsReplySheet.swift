import SwiftUI

/// Send a reply (1.0.10): a private message to the developer about one News post, with an optional email address for
/// an answer. Only the feedback admin page shows it; other players never see it, and the sheet says so first. A form, so
/// a controller drives it like Settings (`padNavigatesForms`): A on a field opens the keyboard, A on Send sends, B
/// closes.
struct NewsReplySheet: View {
    let post: NewsPost
    @Environment(\.dismiss) private var dismiss
    @State private var composer: NewsReplyComposer
    @FocusState private var messageFocused: Bool

    init(post: NewsPost, composer: NewsReplyComposer? = nil) {
        self.post = post
        _composer = State(initialValue: composer ?? NewsReplyComposer(post: post.id))
    }

    var body: some View {
        NavigationStack {
            Group {
                if composer.state == .sent { thanks } else { form }
            }
            .navigationTitle("Reply")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if composer.state == .sent {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                } else {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        if composer.state == .sending {
                            ProgressView()
                        } else {
                            Button("Send") { Task { await composer.send() } }
                                .disabled(!composer.canSend)
                                .accessibilityIdentifier("newsReply.send")
                        }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .padNavigatesForms("newsReply") { dismiss() }
    }

    private var form: some View {
        Form {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: post.text(in: FeedbackAPI.appLanguage).title)
                            .font(.subheadline.weight(.semibold))
                        Text("Only the Texel developer reads replies. Other players never see them.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "lock.fill").foregroundStyle(Theme.v)
                }
                .accessibilityElement(children: .combine)
            }
            Section {
                TextField("Your message", text: $composer.message, axis: .vertical)
                    .lineLimit(4...10)
                    .focused($messageFocused)
                    .accessibilityIdentifier("newsReply.message")
            } footer: {
                HStack(alignment: .firstTextBaseline) {
                    if composer.messageHasEmail {
                        Text("Email addresses in the message are removed. To get an answer, put yours in the email field.")
                            .foregroundStyle(.orange)
                    }
                    Spacer(minLength: 8)
                    Text(verbatim: "\(composer.message.count)/\(NewsReplyComposer.messageLimit)").monospacedDigit()
                        .accessibilityLabel(String(format: "%lld of %lld characters".localized, composer.message.count,
                                                   NewsReplyComposer.messageLimit))
                }
            }
            Section {
                TextField("Email (optional)", text: $composer.contact)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("newsReply.contact")
            } footer: {
                if composer.contactIsValid {
                    Text("Add your email only if you'd like an answer. It's used for nothing else.")
                } else {
                    Text("That doesn't look like an email address.").foregroundStyle(.orange)
                }
            }
            if case .failed(let message) = composer.state {
                Section {
                    Label { Text(verbatim: message) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section {
                // Send in the list too, where a controller reaches it (the bar's buttons are out of its way).
                Button {
                    Task { await composer.send() }
                } label: {
                    HStack {
                        Spacer()
                        if composer.state == .sending {
                            ProgressView()
                        } else if case .failed = composer.state {
                            Text("Try again").font(.body.weight(.semibold))
                        } else {
                            Text("Send").font(.body.weight(.semibold))
                        }
                        Spacer()
                    }
                }
                .disabled(!composer.canSend)
                .accessibilityIdentifier(composer.state == .editing ? "newsReply.sendRow" : "newsReply.retry")
            }
        }
        .disabled(composer.state == .sending)
        .onAppear {
            // With a controller the ring comes first; the keyboard opens when A is pressed on the field.
            if TexelObjects.shared?.pad.isConnected != true { messageFocused = true }
        }
    }

    private var thanks: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(Theme.v)
            Text("Thanks! Your reply was sent.")
                .font(Theme.display(20, weight: .bold))
                .multilineTextAlignment(.center)
            Text(composer.trimmedContact.isEmpty
                 ? "Only the Texel developer will read it."
                 : "Only the Texel developer will read it. If it needs an answer, it will come to your email.")
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("newsReply.done")
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
