import CoreGraphics
import CoreTransferable
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Imports any `PhotosPicker` asset (48MP ProRAW, HEIC, HDR Display P3, Live Photo still frame, PNG, or JPEG)
/// via either file-backed URL downsampling or raw image data on PhotosUI's background queue.
nonisolated struct PickedAvatarImage: Transferable, Sendable {
    let compressedBase64: String?
    let rawData: Data?

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            if let base64 = AvatarImageHelper.makeCompressedBase64(fromFileURL: received.file) {
                return PickedAvatarImage(compressedBase64: base64, rawData: nil)
            }
            let data = try Data(contentsOf: received.file)
            return PickedAvatarImage(
                compressedBase64: AvatarImageHelper.makeCompressedBase64(from: data),
                rawData: data
            )
        }
        DataRepresentation(importedContentType: .image) { data in
            PickedAvatarImage(
                compressedBase64: AvatarImageHelper.makeCompressedBase64(from: data),
                rawData: data
            )
        }
    }
}

enum AvatarImageHelper {
    nonisolated static let maxBase64Length = 90_000
    nonisolated static let maxRemoteBase64Length = 98_304
    nonisolated static let targetDimension: CGFloat = 256
    nonisolated private static let maxSourceThumbnailPixelSize = 1024

    private static var lastCachedBase64: String = ""
    private static var lastCachedImage: UIImage?

    nonisolated static func makeCompressedBase64(fromFileURL fileURL: URL) -> String? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, sourceOptions as CFDictionary),
              let cgImage = createNormalizedThumbnail(from: source) else {
            guard let fallbackData = try? Data(contentsOf: fileURL) else { return nil }
            return makeCompressedBase64(from: fallbackData)
        }
        return encodeCenterCroppedSquareJPEG(cgImage: cgImage)
    }

    nonisolated static func makeCompressedBase64(from rawImageData: Data) -> String? {
        guard !rawImageData.isEmpty else { return nil }

        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        if let source = CGImageSourceCreateWithData(rawImageData as CFData, sourceOptions as CFDictionary),
           let cgImage = createNormalizedThumbnail(from: source) {
            if let encoded = encodeCenterCroppedSquareJPEG(cgImage: cgImage) {
                return encoded
            }
        }

        guard let fallbackUIImage = UIImage(data: rawImageData) else {
            return nil
        }
        return makeCompressedBase64(fromNormalizedUIImage: fallbackUIImage)
    }

    static func makeCompressedBase64(from image: UIImage) -> String? {
        makeCompressedBase64(fromNormalizedUIImage: image)
    }

    nonisolated private static func makeCompressedBase64(fromNormalizedUIImage image: UIImage) -> String? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        format.preferredRange = .standard

        let dimension = targetDimension
        let targetSize = CGSize(width: dimension, height: dimension)
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)

        let squareImage = renderer.image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: targetSize))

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

        if let cgImage = squareImage.cgImage,
           let encoded = encodeJPEGDataAsBoundedBase64(cgImage: cgImage) {
            return encoded
        }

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

    nonisolated private static func createNormalizedThumbnail(from source: CGImageSource) -> CGImage? {
        guard CGImageSourceGetCount(source) > 0 else { return nil }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSourceThumbnailPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
    }

    nonisolated private static func encodeCenterCroppedSquareJPEG(cgImage: CGImage) -> String? {
        let srcWidth = CGFloat(cgImage.width)
        let srcHeight = CGFloat(cgImage.height)
        guard srcWidth > 0, srcHeight > 0 else { return nil }

        let dimension = Int(targetDimension)
        let dimFloat = CGFloat(dimension)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue

        guard let context = CGContext(
            data: nil,
            width: dimension,
            height: dimension,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        context.interpolationQuality = .high
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: dimFloat, height: dimFloat))

        let scale = max(dimFloat / srcWidth, dimFloat / srcHeight)
        let scaledWidth = srcWidth * scale
        let scaledHeight = srcHeight * scale
        let drawRect = CGRect(
            x: (dimFloat - scaledWidth) / 2.0,
            y: (dimFloat - scaledHeight) / 2.0,
            width: scaledWidth,
            height: scaledHeight
        )
        context.draw(cgImage, in: drawRect)

        guard let croppedCGImage = context.makeImage() else {
            return nil
        }
        return encodeJPEGDataAsBoundedBase64(cgImage: croppedCGImage)
    }

    nonisolated private static func encodeJPEGDataAsBoundedBase64(cgImage: CGImage) -> String? {
        let qualities: [CGFloat] = [0.78, 0.62, 0.48, 0.35, 0.22]
        for quality in qualities {
            let mutableData = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                mutableData as CFMutableData,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else {
                continue
            }
            let options: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: quality,
            ]
            CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
            if CGImageDestinationFinalize(destination) {
                let encoded = (mutableData as Data).base64EncodedString()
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

    // MARK: - Per-UID Local Disk Cache (Shared App Group Container + Scoped Backup)

    nonisolated private static func defaultSharedRootDirectory(fileManager: FileManager) -> URL {
        if let groupContainer = fileManager.containerURL(
            forSecurityApplicationGroupIdentifier: SharedStore.appGroupIdentifier
        ) {
            return groupContainer
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Application Support", isDirectory: true)
        }
        return fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
    }

    nonisolated private static func legacyAppPrivateAvatarFileURL(
        forUID uid: String,
        fileManager: FileManager
    ) -> URL? {
        guard let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let token = SharedStore.sanitizedUserToken(uid)
        return appSupport
            .appendingPathComponent("Soundly", isDirectory: true)
            .appendingPathComponent("Avatars", isDirectory: true)
            .appendingPathComponent("avatar_\(token).b64", isDirectory: false)
    }

    nonisolated static func avatarFileURL(
        forUID uid: String,
        baseDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) -> URL {
        let rootDir = baseDirectory ?? defaultSharedRootDirectory(fileManager: fileManager)
        let avatarsDir = rootDir
            .appendingPathComponent("Soundly", isDirectory: true)
            .appendingPathComponent("Avatars", isDirectory: true)
        let token = SharedStore.sanitizedUserToken(uid)
        return avatarsDir.appendingPathComponent("avatar_\(token).b64", isDirectory: false)
    }

    nonisolated static func loadLocalAvatarBase64(
        forUID uid: String,
        baseDirectory: URL? = nil,
        defaults: UserDefaults? = nil,
        fileManager: FileManager = .default
    ) -> String {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let primaryURL = avatarFileURL(forUID: trimmed, baseDirectory: baseDirectory, fileManager: fileManager)
        if let primaryValue = readValidAvatarString(at: primaryURL, fileManager: fileManager) {
            if let backupDefaults = resolvedBackupDefaults(baseDirectory: baseDirectory, explicitDefaults: defaults) {
                let scopedKey = SharedStore.scopedKey(SharedStore.profileAvatarBase64Key, forUID: trimmed)
                if backupDefaults.string(forKey: scopedKey) != primaryValue {
                    backupDefaults.set(primaryValue, forKey: scopedKey)
                }
            }
            return primaryValue
        }

        // Seamless migration from legacy app-private Application Support directory (before App Group move).
        if baseDirectory == nil,
           let legacyURL = legacyAppPrivateAvatarFileURL(forUID: trimmed, fileManager: fileManager),
           legacyURL.path != primaryURL.path,
           let migratedValue = readValidAvatarString(at: legacyURL, fileManager: fileManager) {
            writeAvatarFile(migratedValue, to: primaryURL, fileManager: fileManager)
            try? fileManager.removeItem(at: legacyURL)
            if let backupDefaults = resolvedBackupDefaults(baseDirectory: nil, explicitDefaults: defaults) {
                backupDefaults.set(
                    migratedValue,
                    forKey: SharedStore.scopedKey(SharedStore.profileAvatarBase64Key, forUID: trimmed)
                )
            }
            return migratedValue
        }

        // Self-healing fallback from per-UID App Group UserDefaults backup if file was ever displaced.
        if let backupDefaults = resolvedBackupDefaults(baseDirectory: baseDirectory, explicitDefaults: defaults) {
            let scopedKey = SharedStore.scopedKey(SharedStore.profileAvatarBase64Key, forUID: trimmed)
            if let backedUp = backupDefaults.string(forKey: scopedKey),
               !backedUp.isEmpty,
               backedUp.count <= maxRemoteBase64Length {
                writeAvatarFile(backedUp, to: primaryURL, fileManager: fileManager)
                return backedUp
            }
        }

        return ""
    }

    @discardableResult
    nonisolated static func saveLocalAvatarBase64(
        _ base64String: String,
        forUID uid: String,
        baseDirectory: URL? = nil,
        defaults: UserDefaults? = nil,
        fileManager: FileManager = .default
    ) -> Bool {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let fileURL = avatarFileURL(forUID: trimmed, baseDirectory: baseDirectory, fileManager: fileManager)
        let backupDefaults = resolvedBackupDefaults(baseDirectory: baseDirectory, explicitDefaults: defaults)
        let scopedBackupKey = SharedStore.scopedKey(SharedStore.profileAvatarBase64Key, forUID: trimmed)

        if base64String.isEmpty {
            try? fileManager.removeItem(at: fileURL)
            if baseDirectory == nil,
               let legacyURL = legacyAppPrivateAvatarFileURL(forUID: trimmed, fileManager: fileManager) {
                try? fileManager.removeItem(at: legacyURL)
            }
            backupDefaults?.removeObject(forKey: scopedBackupKey)
            return true
        }

        let wroteFile = writeAvatarFile(base64String, to: fileURL, fileManager: fileManager)
        backupDefaults?.set(base64String, forKey: scopedBackupKey)
        return wroteFile || (backupDefaults != nil)
    }

    nonisolated static func deleteLocalAvatar(
        forUID uid: String,
        baseDirectory: URL? = nil,
        defaults: UserDefaults? = nil,
        fileManager: FileManager = .default
    ) {
        _ = saveLocalAvatarBase64(
            "",
            forUID: uid,
            baseDirectory: baseDirectory,
            defaults: defaults,
            fileManager: fileManager
        )
    }

    nonisolated private static func resolvedBackupDefaults(
        baseDirectory: URL?,
        explicitDefaults: UserDefaults?
    ) -> UserDefaults? {
        if let explicitDefaults {
            return explicitDefaults
        }
        return baseDirectory == nil ? SharedStore.defaults : nil
    }

    nonisolated private static func readValidAvatarString(
        at fileURL: URL,
        fileManager: FileManager
    ) -> String? {
        guard fileManager.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let string = String(data: data, encoding: .utf8),
              !string.isEmpty,
              string.count <= maxRemoteBase64Length else {
            return nil
        }
        return string
    }

    @discardableResult
    nonisolated private static func writeAvatarFile(
        _ base64String: String,
        to fileURL: URL,
        fileManager: FileManager
    ) -> Bool {
        let dir = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        guard let data = base64String.data(using: .utf8) else {
            return false
        }
        do {
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            do {
                try data.write(to: fileURL, options: [.atomic])
                return true
            } catch {
                return false
            }
        }
    }
}
