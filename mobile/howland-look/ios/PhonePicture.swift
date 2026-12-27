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

    enum Photo { case data(Data), cloud, missing }

    private final class Box { var photo = Photo.missing }

    static func photo(_ asset: PHAsset) -> Photo {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.isNetworkAccessAllowed = false
        let box = Box()
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
            if let data {
                box.photo = .data(data)
            } else if (info?[PHImageResultIsInCloudKey] as? NSNumber)?.boolValue == true {
                box.photo = .cloud
            }
        }
        return box.photo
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
