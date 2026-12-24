import QuickLook
import SwiftUI
import VoipMsCore

struct MessageRow: View {
    @Environment(AppModel.self) private var model
    let message: Message
    let isLastSent: Bool
    let error: String?

    @State private var isShowingTime = false
    @State private var isConfirmingDelete = false

    private var alignment: HorizontalAlignment { message.isIncoming ? .leading : .trailing }

    var body: some View {
        HStack(spacing: 0) {
            if !message.isIncoming { Spacer(minLength: 60) }
            VStack(alignment: alignment, spacing: 4) {
                ForEach(message.media, id: \.self) { link in
                    AttachmentView(link: link, isIncoming: message.isIncoming)
                }
                if !message.text.isEmpty || message.media.isEmpty { bubble }
                status
                if isShowingTime {
                    Text(message.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                }
            }
            .frame(maxWidth: 520, alignment: message.isIncoming ? .leading : .trailing)
            if message.isIncoming { Spacer(minLength: 60) }
        }
        .contextMenu {
            if !message.text.isEmpty {
                Button("Copy Text", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
                ShareLink(item: message.text)
            }
            if message.status == .notSent {
                Button("Send Again", systemImage: "arrow.clockwise") { model.sendAgain(message) }
            }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { isConfirmingDelete = true }
        }
        .confirmationDialog("Delete this message?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await model.delete(message) } }
        } message: {
            Text("It's deleted on this device. VoIP.ms keeps its copy.")
        }
    }

    private var bubble: some View {
        Text(message.text.isEmpty ? AttributedString(message.summary) : Self.withLinks(message.text))
            .foregroundStyle(message.isIncoming ? Color.primary : .white)
            .tint(message.isIncoming ? Style.outgoingBubble : .white)
            .textSelection(.enabled)
            .padding(.vertical, 9)
            .padding(.horizontal, 13)
            .background(
                message.isIncoming ? Style.incomingBubble : Style.outgoingBubble,
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .opacity(message.status == .notSent ? 0.6 : 1)
            .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { isShowingTime.toggle() } }
    }

    @ViewBuilder
    private var status: some View {
        switch message.status {
        case .notSent:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(error.map { "Not sent. \($0)" } ?? "Not sent", systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                Button("Send Again") { model.sendAgain(message) }.buttonStyle(.borderless)
            }
            .font(.caption)
            .padding(.horizontal, 8)
        case .sending:
            Text("Sending…").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
        case .sent where isLastSent:
            // VoIP.ms doesn't tell whether a text was delivered or read.
            Text("Sent").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
        default:
            EmptyView()
        }
    }

    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private static func withLinks(_ text: String) -> AttributedString {
        let result = NSMutableAttributedString(string: text)
        for match in linkDetector?.matches(in: text, range: NSRange(location: 0, length: result.length)) ?? [] {
            guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased()) else { continue }
            result.addAttribute(.link, value: url, range: match.range)
        }
        return AttributedString(result)
    }
}

/// A picture, or a button for any other kind of file. Tapping opens it.
private struct AttachmentView: View {
    @Environment(AppModel.self) private var model
    let link: String
    let isIncoming: Bool

    @State private var image: UIImage?
    @State private var isLoading = false
    @State private var error: String?
    @State private var preview: URL?

    var body: some View {
        Button {
            Task { await open() }
        } label: {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 320, maxHeight: 320, alignment: isIncoming ? .leading : .trailing)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            } else {
                Label {
                    Text(error ?? (isLoading ? "Downloading…" : "Open Attachment"))
                } icon: {
                    if isLoading { ProgressView() } else { Image(systemName: error == nil ? "paperclip" : "exclamationmark.triangle") }
                }
                .font(.subheadline)
                .padding(.vertical, 12)
                .padding(.horizontal, 14)
                .background(Style.incomingBubble, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(image == nil ? "Attachment" : "Picture")
        .quickLookPreview($preview)
        .task {
            if model.loadsPictures || link.hasPrefix(MediaStore.localPrefix) { _ = await load() }
        }
    }

    private func open() async {
        if let file = await load() { preview = file }
    }

    private func load() async -> URL? {
        guard !isLoading else { return nil }
        isLoading = true
        defer { isLoading = false }
        do {
            let file = try await model.services.media.file(for: link)
            if image == nil { image = await MediaStore.thumbnail(of: file) }
            error = nil
            return file
        } catch is CancellationError {
            return nil
        } catch {
            if (error as? URLError)?.code != .cancelled { self.error = "Couldn't load. Tap to try again." }
            return nil
        }
    }
}
