import SwiftUI
import VoipMsCore

/// One conversation. The layout follows SwiftGMessages (MIT License, see THIRD-PARTY.md).
struct ThreadView: View {
    @Environment(AppModel.self) private var model
    let id: ConversationID

    @State private var isNearBottom = true
    @State private var isLoadingOlder = false
    @State private var isConfirmingDelete = false

    private static let bottom = "bottom"

    private var title: String { model.contacts.title(for: id.contact) }
    private var isArchived: Bool { model.conversations.first { $0.id == id }?.isArchived ?? false }

    var body: some View {
        transcript
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ComposerBar(id: id)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
            }
            .navigationTitle(title)
            .navigationSubtitle(subtitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu("Conversation Actions", systemImage: "ellipsis.circle") {
                        Button("Check for Messages", systemImage: "arrow.clockwise") { Task { await model.sync() } }
                            .keyboardShortcut("r")
                        Button("Copy Number", systemImage: "doc.on.doc") { UIPasteboard.general.string = id.contact }
                        Button("Mark as Unread", systemImage: "envelope.badge") { Task { await model.markUnread(id) } }
                        Button(isArchived ? "Unarchive" : "Archive", systemImage: isArchived ? "tray.and.arrow.up" : "archivebox") {
                            Task { await model.setArchived(!isArchived, id) }
                        }
                        Divider()
                        Button("Delete Conversation", systemImage: "trash", role: .destructive) { isConfirmingDelete = true }
                    }
                }
            }
            .confirmationDialog("Delete this conversation?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { Task { await model.deleteConversation(id) } }
            } message: {
                Text("It's deleted on this device. VoIP.ms keeps its copy.")
            }
    }

    private var subtitle: String {
        let formatted = PhoneNumber.formatted(id.contact)
        let contact = formatted == title ? nil : formatted
        let number = model.settings.numbers.count > 1 ? model.number(id.did).map { "with your number \($0.fullTitle)" } : nil
        return [contact, number].compactMap(\.self).joined(separator: " ")
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 5) {
                    if model.hasOlderMessages {
                        Button("Load Earlier Messages", systemImage: "arrow.up") { loadOlder(proxy) }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .disabled(isLoadingOlder)
                    }

                    let messages = model.messages
                    let headers = Self.headers(for: messages)
                    let lastSent = messages.last { !$0.isIncoming }?.id
                    ForEach(messages) { message in
                        VStack(spacing: 5) {
                            if let header = headers[message.id] {
                                Text(header)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 12)
                                    .padding(.bottom, 4)
                            }
                            MessageRow(
                                message: message, isLastSent: message.id == lastSent, error: model.sendErrors[message.id]
                            )
                        }
                        .id(message.id)
                    }

                    Color.clear.frame(height: 1).id(Self.bottom)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.maxY >= geometry.contentSize.height - 120
            } action: { _, nearBottom in
                isNearBottom = nearBottom
            }
            .onChange(of: model.messages.last?.id) {
                // Follow new messages only when already reading the newest ones, or after sending.
                guard isNearBottom || model.messages.last?.isIncoming == false else { return }
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.bottom, anchor: .bottom) }
            }
        }
    }

    private func loadOlder(_ proxy: ScrollViewProxy) {
        isLoadingOlder = true
        let first = model.messages.first?.id
        Task {
            await model.loadOlderMessages()
            isLoadingOlder = false
            // Stay on the message that was at the top instead of jumping.
            if let first { proxy.scrollTo(first, anchor: .top) }
        }
    }

    /// A heading above the first message of each day, and after any gap of an hour or more.
    private static func headers(for messages: [Message]) -> [Int64: String] {
        var headers: [Int64: String] = [:]
        var previous: Date?
        for message in messages {
            let isSameStretch = previous.map {
                message.date.timeIntervalSince($0) < 3600 && Calendar.current.isDate($0, inSameDayAs: message.date)
            } ?? false
            if !isSameStretch { headers[message.id] = message.date.formatted(date: .abbreviated, time: .shortened) }
            previous = message.date
        }
        return headers
    }
}
