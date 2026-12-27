// Copyright Ayers Electronics Inc. All rights reserved.
import ImageIO
import PDFKit
import Photos
import UIKit
import Vision

/// Reads and shows pictures with the system's own tools. Nothing is downloaded and nothing is changed.
enum PhonePicture {
    /// Large enough for small print, small enough for a phone's memory.
    static let reading = 2048
    static let showing = 1600

    /// A small copy with fewer dots than this tells nothing.
    private static let smallest = 256

    enum Photo { case picture(CGImage, small: Bool), cloud, missing }

    private final class Box {
        var data: Data?
        var small: UIImage?
        var cloud = false
    }

    /// The photo itself, or if that is only in iCloud, the small copy already on the phone.
    static func photo(_ asset: PHAsset, side: Int, small: Bool = true) -> Photo {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.isNetworkAccessAllowed = false
        let box = Box()
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
            box.data = data
            box.cloud = (info?[PHImageResultIsInCloudKey] as? NSNumber)?.boolValue == true
        }
        if let data = box.data {
            guard let image = upright(data, side: side) else { return .missing }
            // Photos may hand over a lesser version without saying so. Its size tells.
            let whole = min(side, max(asset.pixelWidth, asset.pixelHeight))
            return .picture(image, small: max(image.width, image.height) * 10 < whole * 9)
        }
        guard box.cloud else { return .missing }
        guard small, let image = copy(asset, side: side) else { return .cloud }
        return .picture(image, small: true)
    }

    /// Photos gives its fast, lesser picture only without blocking, so this waits for it. Never on the main thread.
    private static func copy(_ asset: PHAsset, side: Int) -> CGImage? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .fastFormat
        options.isNetworkAccessAllowed = false
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let request = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: side, height: side),
                                                            contentMode: .aspectFit, options: options) { image, _ in
            box.small = image
            done.signal()
        }
        guard done.wait(timeout: .now() + 5) == .success else {
            PHImageManager.default().cancelImageRequest(request)
            return nil
        }
        guard let image = box.small else { return nil }
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        guard max(size.width, size.height) >= CGFloat(smallest) else { return nil }
        if image.imageOrientation == .up, let picture = image.cgImage { return picture }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }.cgImage
    }

    static func upright(_ data: Data, side: Int) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { upright($0, side: side) }
    }

    static func upright(_ file: URL, side: Int) -> CGImage? {
        CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { upright($0, side: side) }
    }

    /// Never opens the full picture, so a very large one does not fill the memory.
    private static func upright(_ source: CGImageSource, side: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func page(_ page: PDFPage, side: Int) -> CGImage? {
        let box = page.bounds(for: .cropBox)
        let longest = max(box.width, box.height)
        guard longest > 0 else { return nil }
        let scale = CGFloat(side) / longest
        let size = CGSize(width: box.width * scale, height: box.height * scale)
        let turned = page.rotation % 180 != 0
        return page.thumbnail(of: turned ? CGSize(width: size.height, height: size.width) : size, for: .cropBox).cgImage
    }

    /// The words in a picture, and what Apple's classifier is fairly sure it shows.
    static func look(_ image: CGImage, labels: Bool) throws -> (text: String, labels: [String]) {
        let words = VNRecognizeTextRequest()
        words.recognitionLevel = .accurate
        words.usesLanguageCorrection = true
        words.automaticallyDetectsLanguage = true
        let shown = VNClassifyImageRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform(labels ? [words, shown] : [words])
        let lines = (words.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        let names = labels ? (shown.results ?? []).filter { $0.hasMinimumRecall(0.01, forPrecision: 0.9) } : []
        return (lines.joined(separator: "\n"), names.map { $0.identifier.replacingOccurrences(of: "_", with: " ") })
    }

    static func encode(_ image: CGImage) -> String? {
        UIImage(cgImage: image).jpegData(compressionQuality: 0.8)?.base64EncodedString()
    }
}
