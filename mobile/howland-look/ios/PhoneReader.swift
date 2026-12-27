// Copyright Ayers Electronics Inc. All rights reserved.
import Foundation
import PDFKit
import Photos
import UniformTypeIdentifiers

/// Reads what the person chose into the index, one photo, file or PDF page at a time, so it can stop
/// between any two. It opens everything for reading only.
final class PhoneReader {
    private static let mostPages = 400
    private static let mostScans = 30
    private static let largestFile = 300 << 20
    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isPackageKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .contentTypeKey,
        .ubiquitousItemDownloadingStatusKey
    ]

    private final class Document {
        let pdf: PDFDocument
        let key: String
        let name: String
        let stamp: String
        var next = 0
        var scans = 0
        var part = false
        var found: [(page: Int, text: String)] = []

        init(_ pdf: PDFDocument, key: String, name: String, stamp: String) {
            self.pdf = pdf
            self.key = key
            self.name = name
            self.stamp = stamp
        }
    }

    private let index: PhoneIndex
    private var waiting: [PhoneIndex.Place]
    private var place: PhoneIndex.Place?
    private var photos: PHFetchResult<PHAsset>?
    private var folder: URL?
    private var files: FileManager.DirectoryEnumerator?
    private var document: Document?
    /// What was read before and has not been met again. What is left at the end is gone.
    private var known: [String: (id: Int, stamp: String)] = [:]
    private var complete = true
    private var done = 0
    private var counts = ["read": 0, "cloud": 0, "large": 0, "other": 0, "failed": 0, "part": 0, "small": 0]
    private var closed: [String] = []

    init(_ index: PhoneIndex) throws {
        self.index = index
        waiting = try index.places()
    }

    deinit { close() }

    var progress: [String: Any] {
        var all: [String: Any] = counts
        all["place"] = place?.name ?? ""
        all["done"] = done
        all["total"] = photos?.count ?? 0
        all["closed"] = closed
        return all
    }

    /// False when everything has been read.
    func step() throws -> Bool {
        try PhoneFiles.withoutDownloads {
            if let document {
                try readPage(document)
            } else if let photos {
                if done < photos.count { try read(photos.object(at: done)) } else { try leave() }
            } else if let files {
                if let file = files.nextObject() as? URL { try read(file) } else { try leave() }
            } else if waiting.isEmpty {
                return false
            } else {
                try enter(waiting.removeFirst())
            }
            return true
        }
    }

    func close() {
        folder?.stopAccessingSecurityScopedResource()
        (place, photos, folder, files, document, done) = (nil, nil, nil, nil, nil, 0)
    }

    private func enter(_ next: PhoneIndex.Place) throws {
        place = next
        known = try index.known(next.id)
        complete = true
        if next.kind == "photos" {
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            photos = PHAsset.fetchAssets(with: .image, options: options)
            return
        }
        folder = PhoneFiles.open(next, index)
        files = folder.flatMap {
            FileManager.default.enumerator(at: $0, includingPropertiesForKeys: Array(Self.keys),
                                           options: [.skipsPackageDescendants, .producesRelativePathURLs],
                                           errorHandler: { [weak self] _, _ in
                self?.complete = false
                return true
            })
        }
        if files == nil {
            closed.append(next.name)
            close()
        }
    }

    /// Forgets what is no longer there, but only after the whole place was seen.
    private func leave() throws {
        if complete { try index.remove(items: known.values.map(\.id)) }
        close()
    }

    private func count(_ name: String) { counts[name, default: 0] += 1 }

    // MARK: Photos

    private func read(_ asset: PHAsset) throws {
        done += 1
        let stamp = String(asset.modificationDate?.timeIntervalSince1970 ?? 0)
        let less = stamp + " small"
        let before = known.removeValue(forKey: asset.localIdentifier)?.stamp
        if before == stamp { return }
        // The small copy is read once, and never in place of what the full photo said before.
        let useful = before != less && before?.hasSuffix(" small") != false
        switch PhonePicture.photo(asset, side: PhonePicture.reading, small: useful) {
        case .cloud: count(before == less ? "small" : "cloud")
        case .picture(_, let small) where small && !useful: count(before == less ? "small" : "cloud")
        case .missing: count("failed")
        case .picture(let image, let small):
            let taken = asset.creationDate.map { ", " + $0.formatted(date: .long, time: .omitted) } ?? ""
            try keep(image, kind: "photo", key: asset.localIdentifier, name: "Photo" + taken, stamp: small ? less : stamp, small: small)
        }
    }

    private func keep(_ image: CGImage?, kind: String, key: String, name: String, stamp: String, small: Bool = false) throws {
        guard let image, let seen = try? PhonePicture.look(image, labels: true) else { return count("failed") }
        let about = ([kind == "photo" ? name : key] + seen.labels).joined(separator: ", ")
        try keep(seen.text, kind: kind, key: key, name: name, stamp: stamp, small: small, about: about)
    }

    private func keep(_ text: String, kind: String, key: String, name: String, stamp: String, small: Bool = false, about: String) throws {
        // The parts of a text file are numbered. A picture has one place to show, whatever it says.
        let parts = PhoneText.split(text).enumerated().map { (page: kind == "text" ? $0.offset + 1 : 0, text: $0.element) }
        try keep(parts, kind: kind, key: key, name: name, stamp: stamp, small: small, about: about)
    }

    private func keep(_ parts: [(page: Int, text: String)], kind: String, key: String, name: String, stamp: String, small: Bool = false,
                      about: String) throws {
        guard let place else { return }
        // Even without words it can be found by its name, date or what it shows.
        try index.put(place: place.id, kind: kind, key: key, name: name, stamp: stamp, small: small, about: about,
                      passages: parts.isEmpty ? [(page: kind == "pdf" ? 1 : 0, text: "")] : parts)
        count(small ? "small" : "read")
    }

    // MARK: Files

    private func read(_ found: URL) throws {
        let key = found.relativePath
        let file = found.absoluteURL
        let name = file.lastPathComponent
        let values = try? file.resourceValues(forKeys: Self.keys)
        let remote = PhoneFiles.isRemote(file, values?.ubiquitousItemDownloadingStatus)
        if values?.isDirectory == true {
            if name.hasPrefix(".") {
                files?.skipDescendants()
            } else if values?.isPackage == true {
                // A document kept as a folder, as Pages may do.
                done += 1
                count("other")
            } else if remote {
                files?.skipDescendants()
                complete = false
                count("cloud")
            }
            return
        }
        if name.hasPrefix(".") {
            // Older systems leave ".name.icloud" where a file is not downloaded.
            guard name.hasSuffix(".icloud") else { return }
            known[String(key.dropLast(name.count)) + name.dropFirst().dropLast(7)] = nil
            return count("cloud")
        }
        guard let values, values.isRegularFile == true else { return }
        done += 1
        guard let kind = PhoneFiles.kind(values.contentType) else { return count("other") }
        let size = values.fileSize ?? 0
        let stamp = "\(values.contentModificationDate?.timeIntervalSince1970 ?? 0) \(size)"
        let before = known.removeValue(forKey: key)?.stamp
        if remote { return count("cloud") }
        if before == stamp { return }
        if size > Self.largestFile, kind != .text { return count("large") }
        switch kind {
        case .pdf:
            guard let pdf = PDFDocument(url: file), !pdf.isLocked else { return count("failed") }
            document = Document(pdf, key: key, name: name, stamp: stamp)
        case .picture:
            try keep(PhonePicture.upright(file, side: PhonePicture.reading), kind: "picture", key: key, name: name, stamp: stamp)
        case .word:
            guard size <= WordText.largestFile else { return count("large") }
            do {
                let (text, part) = try WordText.read(Data(contentsOf: file))
                if part { count("part") }
                try keep(text, kind: "text", key: key, name: name, stamp: stamp, about: key)
            } catch WordText.Failure.large {
                count("large")
            } catch let error as PhoneIndex.Failure {
                throw error
            } catch { count("failed") }
        case .rich, .text:
            guard let text = try? (kind == .rich ? PhoneFiles.rich(file) : PhoneFiles.text(file)) else { return count("failed") }
            if kind == .text, size > PhoneText.largestText { count("part") }
            try keep(text, kind: "text", key: key, name: name, stamp: stamp, about: key)
        }
    }

    /// A page without words of its own is a scan, so its picture is read instead.
    private func readPage(_ open: Document) throws {
        let at = open.next
        guard at < min(open.pdf.pageCount, Self.mostPages) else {
            document = nil
            if open.part || open.pdf.pageCount > Self.mostPages { count("part") }
            return try keep(open.found, kind: "pdf", key: open.key, name: open.name, stamp: open.stamp, about: open.key)
        }
        open.next += 1
        guard let page = open.pdf.page(at: at) else { return }
        var text = page.string ?? ""
        if text.prefix(200).filter({ !$0.isWhitespace }).count < 8 {
            if open.scans < Self.mostScans {
                open.scans += 1
                if let image = PhonePicture.page(page, side: PhonePicture.reading),
                   let seen = try? PhonePicture.look(image, labels: false) { text = seen.text }
            } else {
                open.part = true
            }
        }
        open.found += PhoneText.split(text).map { (page: at + 1, text: $0) }
    }
}
