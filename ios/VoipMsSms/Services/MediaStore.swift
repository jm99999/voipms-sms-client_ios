import CryptoKit
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// A picture that is ready to be sent.
nonisolated struct OutgoingPicture: Identifiable, Sendable {
    let id = UUID()
    var data: Data
    var mimeType: String
    var fileExtension: String

    /// VoIP.ms takes files of up to 1.2 MB. This leaves some room.
    static let maxBytes = 1_000_000

    /// Makes a picture small enough. Re-encoding also removes the place where it was taken.
    @concurrent static func prepare(_ data: Data) async throws -> OutgoingPicture {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw CocoaError(.fileReadCorruptFile) }
        // An animated GIF would stop moving.
        if CGImageSourceGetType(source) as String? == UTType.gif.identifier, data.count <= maxBytes {
            return OutgoingPicture(data: data, mimeType: "image/gif", fileExtension: "gif")
        }
        for (size, quality) in [(2048, 0.8), (1600, 0.75), (1280, 0.7), (1024, 0.6), (800, 0.5)] {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: quality) else { break }
            if jpeg.count <= maxBytes { return OutgoingPicture(data: jpeg, mimeType: "image/jpeg", fileExtension: "jpg") }
        }
        throw CocoaError(.fileReadCorruptFile)
    }
}

/// Pictures and other files in messages: downloaded ones in the caches folder, sent ones with the messages.
nonisolated struct MediaStore: Sendable {
    static let localPrefix = "local:"

    var sentFolder: URL
    var cacheFolder: URL

    func saveSent(_ picture: OutgoingPicture) throws -> String {
        try FileManager.default.createDirectory(at: sentFolder, withIntermediateDirectories: true)
        let name = "\(picture.id.uuidString).\(picture.fileExtension)"
        try picture.data.write(to: sentFolder.appendingPathComponent(name), options: .atomic)
        return Self.localPrefix + name
    }

    func sentFile(_ link: String) -> URL? {
        guard link.hasPrefix(Self.localPrefix) else { return nil }
        // Only a file name, also when the link came from an imported database.
        return sentFolder.appendingPathComponent(URL(fileURLWithPath: String(link.dropFirst(Self.localPrefix.count))).lastPathComponent)
    }

    /// Returns the file behind a link, downloading it the first time.
    @concurrent func file(for link: String) async throws -> URL {
        if let sent = sentFile(link) { return sent }
        guard var parts = URLComponents(string: link), parts.scheme == "https" || parts.scheme == "http" else { throw URLError(.badURL) }
        parts.scheme = "https"
        guard let url = parts.url else { throw URLError(.badURL) }

        let folder = cacheFolder.appendingPathComponent(SHA256.hash(data: Data(link.utf8)).map { String(format: "%02x", $0) }.joined())
        if let cached = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first { return cached }

        let (download, response) = try await URLSession.shared.download(from: url)
        defer { try? FileManager.default.removeItem(at: download) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var name = url.lastPathComponent.isEmpty || url.lastPathComponent == "/" ? "Attachment" : url.lastPathComponent
        if UTType(filenameExtension: url.pathExtension)?.isDynamic ?? true,
           let type = response.mimeType.flatMap({ UTType(mimeType: $0) }), let ext = type.preferredFilenameExtension {
            name = "Attachment.\(ext)"
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: download, to: file)
        return file
    }

    /// A smaller version for the conversation, or nil if the file isn't a picture.
    @concurrent static func thumbnail(of file: URL) async -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 960,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }

    func deleteAll() {
        try? FileManager.default.removeItem(at: sentFolder)
        try? FileManager.default.removeItem(at: cacheFolder)
    }
}
