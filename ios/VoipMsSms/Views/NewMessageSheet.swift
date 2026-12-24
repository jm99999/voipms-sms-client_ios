import SwiftUI
import VoipMsCore

/// Picks who to text and from which number. The message itself is written in the conversation.
struct NewMessageSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var did = ""
    @FocusState private var isFocused: Bool

    private var typedNumber: String? { PhoneNumber.recipient(query) }

    private var matches: [ContactEntry] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return model.contacts.entries }
        let digits = PhoneNumber.digits(query)
        return model.contacts.entries.filter {
            $0.name.localizedStandardContains(query) || (!digits.isEmpty && $0.number.contains(digits))
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Text("To:").foregroundStyle(.secondary)
                        TextField("Name or phone number", text: $query)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.words)
                            .focused($isFocused)
                            .submitLabel(.go)
                            .onSubmit { if let number = typedNumber ?? matches.first?.number { open(number) } }
                    }
                    if model.settings.shownNumbers.count > 1 {
                        Picker("From", selection: $did) {
                            ForEach(model.settings.shownNumbers) { Text($0.title).tag($0.did) }
                        }
                    }
                }
                if let typedNumber, !matches.contains(where: { $0.number == typedNumber }) {
                    Section {
                        Button("Text \(PhoneNumber.formatted(typedNumber))", systemImage: "square.and.pencil") { open(typedNumber) }
                    }
                }
                Section {
                    ForEach(matches) { contact in
                        Button { open(contact.number) } label: { row(contact) }
                            .buttonStyle(.plain)
                    }
                } footer: {
                    if matches.isEmpty, typedNumber == nil {
                        Text(query.isEmpty
                            ? "Type a phone number. To pick from your contacts, allow access to them in the Settings app."
                            : "No contact matches. VoIP.ms can text 10-digit numbers in the US and Canada, and short codes.")
                    }
                }
            }
            .navigationTitle("New Message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
            }
        }
        .onAppear {
            did = model.onlyDID ?? model.selection?.did ?? model.settings.shownNumbers.first?.did ?? ""
            isFocused = true
        }
    }

    private func row(_ contact: ContactEntry) -> some View {
        HStack(spacing: 12) {
            AvatarView(title: contact.name, number: contact.number, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(contact.name)
                Text([contact.label, PhoneNumber.formatted(contact.number)].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private func open(_ number: String) {
        guard !did.isEmpty else { return }
        model.open(ConversationID(did: did, contact: number))
        dismiss()
    }
}
