import GameController
import PhotosUI
import SwiftUI
import VoipMsCore

struct ComposerBar: View {
    @Environment(AppModel.self) private var model
    let id: ConversationID

    // Kept here, not in the thread view, so typing doesn't redraw the messages.
    @State private var text = ""
    @State private var hasDraft = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var pictures: [OutgoingPicture] = []
    @State private var isPreparing = false
    @FocusState private var isFocused: Bool

    private var canSend: Bool {
        !isPreparing && (!pictures.isEmpty || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.settings.numbers.count > 1, let number = model.number(id.did) {
                HStack(spacing: 6) {
                    Text("Sending from").font(.caption).foregroundStyle(.secondary)
                    NumberTag(number: number)
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 10)
                .background(.bar, in: Capsule())
                .frame(maxWidth: .infinity)
            }
            if isPreparing || !pictures.isEmpty { pictureStrip }
            HStack(alignment: .bottom, spacing: 8) {
                PhotosPicker(selection: $picked, maxSelectionCount: 3, matching: .images) {
                    Image(systemName: "plus")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel("Add Pictures")

                HStack(alignment: .bottom, spacing: 4) {
                    TextField("Text message", text: $text, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...8)
                        .padding(.leading, 16)
                        .padding(.vertical, 11)
                        .focused($isFocused)
                        .onKeyPress(.return, phases: .down) { press in
                            // Return sends; Shift-Return starts a new line.
                            guard !press.modifiers.contains(.shift) else { return .ignored }
                            send()
                            return .handled
                        }
                    if pictures.isEmpty, let counter = MessageText.counter(for: text) {
                        Text(counter)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .padding(.bottom, 14)
                            .accessibilityLabel("Characters left, and number of messages: \(counter)")
                    }
                    Button(action: send) {
                        Image(systemName: "arrow.up")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(canSend ? Style.outgoingBubble : Color.secondary.opacity(0.35), in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityLabel("Send")
                }
                .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        }
        .task {
            text = await model.draft(for: id)
            hasDraft = true
            // With a keyboard attached, be ready to type. Without one this would bring up the on-screen
            // keyboard every time a conversation is opened.
            if GCKeyboard.coalesced != nil { isFocused = true }
        }
        .onChange(of: text) { _, text in
            if hasDraft { model.setDraft(text, for: id) }
        }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task { await prepare(items) }
        }
    }

    private var pictureStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(pictures) { picture in
                    if let image = UIImage(data: picture.data) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 84, height: 84)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .overlay(alignment: .topTrailing) {
                                Button("Remove Picture", systemImage: "xmark.circle.fill") {
                                    pictures.removeAll { $0.id == picture.id }
                                }
                                .labelStyle(.iconOnly)
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.6))
                                .font(.title3)
                                .padding(4)
                            }
                    }
                }
                if isPreparing { ProgressView().frame(width: 84, height: 84) }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func prepare(_ items: [PhotosPickerItem]) async {
        isPreparing = true
        defer { isPreparing = false }
        for item in items where pictures.count < 3 {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw CocoaError(.fileReadUnknown) }
                pictures.append(try await OutgoingPicture.prepare(data))
            } catch {
                model.alert = "That picture couldn't be used: \(error.localizedDescription)"
            }
        }
    }

    private func send() {
        guard canSend, model.send(text, pictures: pictures, to: id) else { return }
        text = ""
        pictures = []
    }
}
