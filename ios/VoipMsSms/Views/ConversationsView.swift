import SwiftUI
import VoipMsCore

struct ConversationsView: View {
    @Environment(AppModel.self) private var model
    @State private var isWriting = Demo.screen == "newMessage"
    @State private var isShowingSettings = Demo.screen == "settings"
    @State private var toDelete: Conversation?

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.selection) {
                ForEach(model.conversations) { conversation in
                    ConversationRow(conversation: conversation)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 60 } // Under the text, not the picture.
                        .tag(conversation.id)
                        .contextMenu { actions(for: conversation) }
                        .swipeActions(edge: .trailing) {
                            Button("Delete", systemImage: "trash") { toDelete = conversation }.tint(.red)
                            archiveButton(for: conversation).tint(.indigo)
                        }
                        .swipeActions(edge: .leading) { readButton(for: conversation).tint(.blue) }
                }
                .listSectionSeparator(.hidden, edges: .top)
            }
            .listStyle(.plain)
            .overlay { placeholder }
            .safeAreaInset(edge: .top, spacing: 0) {
                if model.settings.shownNumbers.count > 1 { NumberBar().background(.bar) }
            }
            .refreshable { await model.sync() }
            .safeAreaInset(edge: .bottom, spacing: 0) { statusBar }
            .navigationTitle(model.folder.rawValue)
            .navigationSubtitle(subtitle)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $model.searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Names, numbers and messages")
            .navigationSplitViewColumnWidth(min: 300, ideal: 350, max: 420)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { menu }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New Message", systemImage: "square.and.pencil") { isWriting = true }
                        .keyboardShortcut("n")
                        .disabled(model.settings.shownNumbers.isEmpty)
                }
            }
        } detail: {
            // A new stack for each conversation, so a draft or a scroll position can never carry over.
            NavigationStack {
                if let id = model.selection {
                    ThreadView(id: id).id(id)
                } else {
                    ContentUnavailableView(
                        "No Conversation Selected", systemImage: "bubble.left.and.bubble.right",
                        description: Text("Choose one from the list, or start a new message.")
                    )
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .sheet(isPresented: $isWriting) { NewMessageSheet() }
        .sheet(isPresented: $isShowingSettings) { SettingsView() }
        .confirmationDialog(
            "Delete this conversation?", isPresented: Binding { toDelete != nil } set: { if !$0 { toDelete = nil } },
            titleVisibility: .visible, presenting: toDelete
        ) { conversation in
            Button("Delete", role: .destructive) { Task { await model.deleteConversation(conversation.id) } }
        } message: { _ in
            Text("It's deleted on this device. VoIP.ms keeps its copy.")
        }
    }

    private var subtitle: String {
        guard model.settings.shownNumbers.count > 1 else { return "" }
        return model.onlyDID.flatMap(model.number)?.fullTitle ?? "All numbers"
    }

    private var menu: some View {
        @Bindable var model = model
        return Menu("Filters and Settings", systemImage: "ellipsis.circle") {
            Picker("Show", selection: $model.folder) {
                Label("Messages", systemImage: "tray").tag(AppModel.Folder.inbox)
                Label("Archived", systemImage: "archivebox").tag(AppModel.Folder.archived)
            }
            Button("Settings", systemImage: "gearshape") { isShowingSettings = true }
                .keyboardShortcut(",")
        }
    }

    // MARK: - Actions

    @ViewBuilder
    private func actions(for conversation: Conversation) -> some View {
        readButton(for: conversation)
        archiveButton(for: conversation)
        Button("Copy Number", systemImage: "doc.on.doc") { UIPasteboard.general.string = conversation.id.contact }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { toDelete = conversation }
    }

    @ViewBuilder
    private func readButton(for conversation: Conversation) -> some View {
        if conversation.unreadCount > 0 {
            Button("Mark as Read", systemImage: "envelope.open") { Task { await model.markRead(conversation.id) } }
        } else if conversation.message != nil {
            Button("Mark as Unread", systemImage: "envelope.badge") { Task { await model.markUnread(conversation.id) } }
        }
    }

    private func archiveButton(for conversation: Conversation) -> some View {
        Button(conversation.isArchived ? "Unarchive" : "Archive", systemImage: conversation.isArchived ? "tray.and.arrow.up" : "archivebox") {
            Task { await model.setArchived(!conversation.isArchived, conversation.id) }
        }
    }

    // MARK: - Status

    @ViewBuilder
    private var placeholder: some View {
        if model.conversations.isEmpty, model.hasLoadedConversations {
            if !model.searchText.isEmpty {
                ContentUnavailableView.search(text: model.searchText)
            } else if model.settings.numbers.isEmpty {
                ContentUnavailableView {
                    Label("No Numbers to Text With", systemImage: "phone.badge.waveform")
                } description: {
                    Text("None of the numbers on your account has SMS turned on. Turn it on at VoIP.ms under DID Numbers > Manage DIDs.")
                } actions: {
                    Button("Check Again") { Task { await model.refreshNumbers() } }
                }
            } else if model.historyProgress == nil {
                ContentUnavailableView(
                    model.folder == .inbox ? "No Messages" : "Nothing Archived", systemImage: "message",
                    description: Text(model.folder == .inbox ? "New conversations appear here." : "Archived conversations appear here.")
                )
            }
        }
    }

    @ViewBuilder
    private var statusBar: some View {
        if let progress = model.historyProgress {
            ProgressView(value: progress) {
                Text("Downloading messages since \(model.settings.startDate.formatted(date: .abbreviated, time: .omitted))…")
                    .font(.footnote)
            }
            .padding(12)
            .background(.bar)
        } else if let error = model.syncError {
            HStack(alignment: .firstTextBaseline) {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                Spacer()
                Button("Retry") { Task { await model.sync() } }.disabled(model.isSyncing)
            }
            .font(.footnote)
            .padding(12)
            .background(.bar)
        }
    }
}

/// Switches between the conversations of all numbers and those of one.
private struct NumberBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // All in view as long as that leaves enough room for the conversations.
        if model.settings.shownNumbers.count <= 7 {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 2) { buttons }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 8) { buttons }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                }
                .scrollIndicators(.hidden)
                .onChange(of: model.onlyDID, initial: true) { _, did in withAnimation { proxy.scrollTo(did ?? "") } }
            }
        }
    }

    @ViewBuilder
    private var buttons: some View {
        button(nil, title: "All Numbers", unread: model.unreadCounts.values.reduce(0, +))
        ForEach(model.settings.shownNumbers) { number in
            button(
                number.did, title: number.title, phone: number.label.isEmpty ? nil : PhoneNumber.formatted(number.did),
                unread: model.unreadCounts[number.did] ?? 0
            )
        }
    }

    private func button(_ did: String?, title: String, phone: String? = nil, unread: Int) -> some View {
        let isSelected = model.onlyDID == did
        return Button { model.onlyDID = did } label: {
            HStack(spacing: 6) {
                if let did { Circle().fill(Style.avatarColor(for: did)).frame(width: 9, height: 9) }
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                    if let phone { Text(phone).font(.caption2).monospacedDigit().opacity(0.8) }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .font(.subheadline.weight(isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? .white : .primary)
            .padding(.horizontal, 12)
            .frame(minHeight: 42)
            .background(isSelected ? Style.outgoingBubble : Color(uiColor: .tertiarySystemFill), in: Capsule())
            .overlay(alignment: .topTrailing) {
                // On the corner, so there's always room for a whole phone number.
                if unread > 0 {
                    Text(unread, format: .number)
                        .font(.caption2.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(.red, in: Capsule())
                        .offset(x: 3, y: -4)
                }
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(did ?? "")
        .accessibilityLabel([title, phone, unread > 0 ? "\(unread) unread" : nil].compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct ConversationRow: View {
    @Environment(AppModel.self) private var model
    let conversation: Conversation

    private var isUnread: Bool { conversation.unreadCount > 0 }

    var body: some View {
        let title = model.contacts.title(for: conversation.id.contact)
        HStack(spacing: 12) {
            AvatarView(title: title, number: conversation.id.contact)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title)
                        .font(.body.weight(isUnread ? .semibold : .regular))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if let date = conversation.message?.date {
                        Text(Self.time(date))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    if isUnread {
                        Circle().fill(Style.outgoingBubble).frame(width: 9, height: 9)
                    }
                }
                preview
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if model.settings.shownNumbers.count > 1, model.onlyDID == nil, let number = model.number(conversation.id.did) {
                    NumberTag(number: number)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isUnread ? "Unread" : "")
    }

    private var preview: Text {
        // While searching, the text shows why the conversation is in the list.
        if let draft = conversation.draft, model.selection != conversation.id, model.searchText.isEmpty {
            return Text("\(Text("Draft:").foregroundStyle(.red)) \(draft)")
        }
        guard let message = conversation.message else { return Text(conversation.draft ?? "") }
        if message.status == .notSent {
            return Text("\(Text("Not sent:").foregroundStyle(.red)) \(message.summary)")
        }
        return Text(message.isIncoming ? message.summary : "You: \(message.summary)")
    }

    private static func time(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if calendar.isDate(date, equalTo: .now, toGranularity: .year) { return date.formatted(.dateTime.month(.abbreviated).day()) }
        return date.formatted(.dateTime.year().month(.abbreviated).day())
    }
}
