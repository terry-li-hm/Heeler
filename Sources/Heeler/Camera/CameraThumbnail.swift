import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct CameraThumbnail: View {
    let shot: CameraCaptureModel.Shot
    @State private var thumbnail: UIImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Rectangle().fill(.quaternary)
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
        .task(id: shot.id) {
            thumbnail = nil
            let data = shot.data
            let result = await Task.detached(priority: .userInitiated) {
                Self.thumbnailData(data)
            }.value
            guard !Task.isCancelled else { return }
            thumbnail = result.flatMap { UIImage(data: $0) }
        }
    }

    /// Decode at thumbnail size and apply EXIF orientation off the main actor.
    private nonisolated static func thumbnailData(_ data: Data) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 384,
        ]
        guard let source = CGImageSourceCreateWithData(
            data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }

        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? output as Data : nil
    }
}
