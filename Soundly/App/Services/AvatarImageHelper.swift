import Foundation
import ImageIO
import UIKit

enum AvatarImageHelper {
    nonisolated static let maxBase64Length = 90_000
    nonisolated static let maxRemoteBase64Length = 98_304
    nonisolated static let targetDimension: CGFloat = 256

    private static var lastCachedBase64: String = ""
    private static var lastCachedImage: UIImage?

    static func makeCompressedBase64(from rawImageData: Data) -> String? {
        guard !rawImageData.isEmpty,
              let image = decodeSourceImage(from: rawImageData) else {
            return nil
        }
        return makeCompressedBase64(from: image)
    }

    private static func decodeSourceImage(from rawImageData: Data) -> UIImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        if let source = CGImageSourceCreateWithData(rawImageData as CFData, sourceOptions as CFDictionary),
           CGImageSourceGetCount(source) > 0 {
            let thumbnailOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 1024,
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) {
                return UIImage(cgImage: cgImage)
            }
        }
        return UIImage(data: rawImageData)
    }

    static func makeCompressedBase64(from image: UIImage) -> String? {
        let squareImage = centerCroppedSquare(from: image, dimension: targetDimension)

        let qualities: [CGFloat] = [0.78, 0.62, 0.48, 0.35, 0.22]
        for quality in qualities {
            if let jpegData = squareImage.jpegData(compressionQuality: quality) {
                let encoded = jpegData.base64EncodedString()
                if !encoded.isEmpty && encoded.count <= maxBase64Length {
                    return encoded
                }
            }
        }
        return nil
    }

    static func decodeImage(from base64String: String) -> UIImage? {
        guard !base64String.isEmpty else {
            return nil
        }
        if base64String == lastCachedBase64, let lastCachedImage {
            return lastCachedImage
        }
        guard let data = Data(base64Encoded: base64String, options: .ignoreUnknownCharacters),
              let decoded = UIImage(data: data) else {
            return nil
        }
        lastCachedBase64 = base64String
        lastCachedImage = decoded
        return decoded
    }

    // MARK: - Per-UID Local Disk Cache (Application Support/Soundly/Avatars)

    nonisolated static func avatarFileURL(
        forUID uid: String,
        baseDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) -> URL {
        let rootDir = baseDirectory
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let avatarsDir = rootDir
            .appendingPathComponent("Soundly", isDirectory: true)
            .appendingPathComponent("Avatars", isDirectory: true)
        let token = SharedStore.sanitizedUserToken(uid)
        return avatarsDir.appendingPathComponent("avatar_\(token).b64", isDirectory: false)
    }

    nonisolated static func loadLocalAvatarBase64(
        forUID uid: String,
        baseDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) -> String {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let fileURL = avatarFileURL(forUID: trimmed, baseDirectory: baseDirectory, fileManager: fileManager)
        guard fileManager.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let string = String(data: data, encoding: .utf8),
              string.count <= maxRemoteBase64Length else {
            return ""
        }
        return string
    }

    nonisolated static func saveLocalAvatarBase64(
        _ base64String: String,
        forUID uid: String,
        baseDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let fileURL = avatarFileURL(forUID: trimmed, baseDirectory: baseDirectory, fileManager: fileManager)
        if base64String.isEmpty {
            try? fileManager.removeItem(at: fileURL)
            return
        }
        let dir = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        if let data = base64String.data(using: .utf8) {
            do {
                try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            } catch {
                try? data.write(to: fileURL, options: [.atomic])
            }
        }
    }

    nonisolated static func deleteLocalAvatar(
        forUID uid: String,
        baseDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) {
        saveLocalAvatarBase64("", forUID: uid, baseDirectory: baseDirectory, fileManager: fileManager)
    }

    // MARK: - Private Geometry

    private static func centerCroppedSquare(from image: UIImage, dimension: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true

        let targetSize = CGSize(width: dimension, height: dimension)
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)

        return renderer.image { _ in
            let sourceSize = image.size
            guard sourceSize.width > 0, sourceSize.height > 0 else { return }

            let scale = max(dimension / sourceSize.width, dimension / sourceSize.height)
            let scaledWidth = sourceSize.width * scale
            let scaledHeight = sourceSize.height * scale
            let drawRect = CGRect(
                x: (dimension - scaledWidth) / 2.0,
                y: (dimension - scaledHeight) / 2.0,
                width: scaledWidth,
                height: scaledHeight
            )
            image.draw(in: drawRect)
        }
    }
}
