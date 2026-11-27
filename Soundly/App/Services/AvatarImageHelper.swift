import Foundation
import UIKit

enum AvatarImageHelper {
    static let maxBase64Length = 90_000
    static let targetDimension: CGFloat = 256

    static func makeCompressedBase64(from rawImageData: Data) -> String? {
        guard let image = UIImage(data: rawImageData) else { return nil }
        let squareImage = centerCroppedSquare(from: image, dimension: targetDimension)

        let qualities: [CGFloat] = [0.78, 0.62, 0.48, 0.35]
        for quality in qualities {
            if let jpegData = squareImage.jpegData(compressionQuality: quality) {
                let encoded = jpegData.base64EncodedString()
                if encoded.count <= maxBase64Length {
                    return encoded
                }
            }
        }
        return nil
    }

    static func decodeImage(from base64String: String) -> UIImage? {
        guard !base64String.isEmpty,
              let data = Data(base64Encoded: base64String) else {
            return nil
        }
        return UIImage(data: data)
    }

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
