// Copyright Ayers Electronics Inc. All rights reserved.
import Capacitor
import Foundation
import PDFKit
import Photos
import PhotosUI
import UIKit

/// The page's only way to the photos and files the person chose. It can look and search. It has no
/// way to change or delete them, and no connection: the paired computer is never told anything.
@objc(HowlandLookPlugin)
public class HowlandLookPlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "HowlandLookPlugin"
    public let jsName = "HowlandLook"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "status", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "addPhotos", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "choosePhotos", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "addFolder", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "removePlace", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "read", returnType: CAPPluginReturnCallback),
        CAPPluginMethod(name: "stop", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "search", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "answer", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "show", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "erase", returnType: CAPPluginReturnPromise)
    ]

    private struct Refusal: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    // The index and the reader are used only on this queue. Between two steps of reading it can search.
    private let queue = DispatchQueue(label: "repair.ayers.howland.look", qos: .userInitiated)
    private var opened: PhoneIndex?
    private var reader: PhoneReader?
    private var told = Date.distantPast
    private var writing: Task<Void, Never>?
    private var picker: FolderPicker?

    override public func load() {
        NotificationCenter.default.addObserver(self, selector: #selector(left), name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    /// Nothing is read behind the person's back, and nothing stays open while the phone is locked.
    @objc private func left() {
        queue.async {
            self.halt()
            self.writing?.cancel()
            self.opened = nil
        }
    }

    // MARK: What Howland may see

    @objc func status(_ call: CAPPluginCall) {
        work(call) { index in
            let places = try index.places().map { ["id": $0.id, "kind": $0.kind, "name": $0.name, "items": $0.items] as [String: Any] }
            let photos: String
            switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
            case .authorized: photos = "all"
            case .limited: photos = "some"
            default: photos = "none"
            }
            let state = PhoneEngines.current().state
            return ["places": places, "photos": photos, "writes": state == .ready, "engine": state.sentence]
        }
    }

    @objc func addPhotos(_ call: CAPPluginCall) {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            self.work(call) { index in
                guard status == .authorized || status == .limited else {
                    throw Refusal("Howland may not see your photos. You can allow it in Settings.")
                }
                if try !index.places().contains(where: { $0.kind == "photos" }) { try index.addPlace(kind: "photos", name: "Photos") }
                return [:]
            }
        }
    }

    @objc func choosePhotos(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            guard let controller = self.bridge?.viewController else { return call.resolve() }
            PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: controller) { _ in call.resolve() }
        }
    }

    @objc func addFolder(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            guard let controller = self.bridge?.viewController else { return call.resolve() }
            let picker = FolderPicker { folder in
                self.picker = nil
                guard let folder else { return call.resolve() }
                self.work(call) { index in try self.add(folder, index) }
            }
            self.picker = picker
            picker.show(from: controller)
        }
    }

    private func add(_ folder: URL, _ index: PhoneIndex) throws -> [String: Any] {
        let allowed = folder.startAccessingSecurityScopedResource()
        defer { if allowed { folder.stopAccessingSecurityScopedResource() } }
        guard let bookmark = try? PhoneFiles.save(folder) else { throw Refusal("Howland could not open this folder.") }
        for place in try index.places() where place.kind == "folder" {
            guard let other = PhoneFiles.open(place, index) else { continue }
            other.stopAccessingSecurityScopedResource()
            if other.standardizedFileURL.path == folder.standardizedFileURL.path { throw Refusal("Howland already reads this folder.") }
        }
        try index.addPlace(kind: "folder", name: folder.lastPathComponent, bookmark: bookmark)
        return ["added": true]
    }

    @objc func removePlace(_ call: CAPPluginCall) {
        let id = call.getInt("id") ?? 0
        work(call) { index in
            self.halt()
            try index.removePlace(id)
            return [:]
        }
    }

    /// Deletes everything Howland read and the list of places. The photos and files are not touched.
    @objc func erase(_ call: CAPPluginCall) {
        queue.async {
            self.halt()
            self.writing?.cancel()
            self.opened = nil
            do {
                let folder = try Self.folder()
                if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
                call.resolve()
            } catch { call.reject("Howland could not delete what it read. Try again.") }
        }
    }

    // MARK: Reading

    @objc func read(_ call: CAPPluginCall) {
        call.keepAlive = true
        queue.async {
            self.halt()
            do {
                let reader = try PhoneReader(self.index())
                self.reader = reader
                self.advance(reader, call)
            } catch { self.finish(call, [:], error) }
        }
    }

    /// One step, then the queue is free for a search before the next.
    private func advance(_ reader: PhoneReader, _ call: CAPPluginCall) {
        queue.async {
            guard self.reader === reader else { return self.finish(call, ["end": "stopped"], nil) }
            do {
                guard ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else {
                    self.halt()
                    return self.finish(call, ["end": "warm"], nil)
                }
                guard try autoreleasepool(invoking: { try reader.step() }) else {
                    let last = reader.progress
                    self.halt()
                    return self.finish(call, last.merging(["end": "done"]) { $1 }, nil)
                }
                if -self.told.timeIntervalSinceNow > 0.4 {
                    self.told = Date()
                    call.resolve(reader.progress)
                }
                self.advance(reader, call)
            } catch {
                self.halt()
                self.opened = nil
                self.finish(call, [:], error)
            }
        }
    }

    private func finish(_ call: CAPPluginCall, _ last: [String: Any], _ error: Error?) {
        call.keepAlive = false
        if let error { call.reject(error.localizedDescription) } else { call.resolve(last) }
        bridge?.releaseCall(call)
    }

    @objc func stop(_ call: CAPPluginCall) {
        queue.async {
            self.halt()
            call.resolve()
        }
    }

    private func halt() {
        reader?.close()
        reader = nil
    }

    // MARK: Looking

    @objc func search(_ call: CAPPluginCall) {
        let question = String((call.getString("question") ?? "").prefix(PhonePrompt.longestQuestion))
        work(call) { index in
            let matches = try index.search(question).map { match in
                [
                    "id": match.id, "kind": match.item.kind, "name": match.item.name, "page": match.page,
                    "text": match.snippet, "whole": match.whole, "small": match.item.small
                ] as [String: Any]
            }
            return ["matches": matches]
        }
    }

    /// Gives the model on this phone the best passages of the same search and nothing else.
    @objc func answer(_ call: CAPPluginCall) {
        let question = String((call.getString("question") ?? "").prefix(PhonePrompt.longestQuestion))
        queue.async {
            do {
                guard let engine = PhoneEngines.current().engine else { return call.resolve() }
                let found = try self.index().search(question).map(self.passage)
                let passages = PhonePrompt.choose(found, question: question, room: engine.room)
                guard !passages.isEmpty else { return call.resolve() }
                self.writing?.cancel()
                self.writing = Task {
                    do {
                        let text = try await engine.write(PhonePrompt.instructions, PhonePrompt.write(passages, question: question))
                        guard let answer = PhonePrompt.read(text, passages, question: question) else { return call.resolve() }
                        call.resolve(["id": answer.id, "text": answer.text])
                    } catch let error as EngineError {
                        call.reject(error.localizedDescription)
                    } catch {
                        call.reject("The answer could not be written.")
                    }
                }
            } catch { self.fail(call, error) }
        }
    }

    /// A picture is described by what it shows as well as by the words in it.
    private func passage(_ match: PhoneIndex.Match) -> PhonePrompt.Passage {
        let paged = match.item.kind == "pdf"
        let picture = match.item.kind == "photo" || match.item.kind == "picture"
        return PhonePrompt.Passage(id: match.id, title: paged ? "\(match.item.name), page \(match.page)" : match.item.name,
                                   text: picture ? "\(match.about)\n\(match.text)" : match.text)
    }

    /// The photo or page itself, read again from where it is.
    @objc func show(_ call: CAPPluginCall) {
        let id = call.getInt("id") ?? 0
        work(call) { index in
            guard let (item, page, text) = try index.item(ofPassage: id) else { throw Refusal("Howland no longer has this.") }
            let (image, small): (CGImage?, Bool) = try PhoneFiles.withoutDownloads {
                try autoreleasepool { try item.kind == "photo" ? self.photo(item, index) : (self.page(item, page, index), false) }
            }
            if let picture = image.flatMap(PhonePicture.encode) { return ["image": picture, "small": small] }
            guard item.kind == "text" else { throw Refusal("Howland could not open this.") }
            return ["text": text]
        }
    }

    private static let gone = "It is no longer there, or Howland may no longer see it."
    private static let cloud = "It is in the cloud now, not on this phone."

    private func photo(_ item: PhoneIndex.Item, _ index: PhoneIndex) throws -> (CGImage?, Bool) {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [item.key], options: nil).firstObject else {
            try index.remove(items: [item.id])
            throw Refusal(Self.gone)
        }
        switch PhonePicture.photo(asset, side: PhonePicture.showing) {
        case .picture(let image, let small): return (image, small)
        case .cloud: throw Refusal(Self.cloud)
        case .missing: return (nil, false)
        }
    }

    /// Nothing for a text file, whose words are shown instead.
    private func page(_ item: PhoneIndex.Item, _ page: Int, _ index: PhoneIndex) throws -> CGImage? {
        guard let place = try index.places().first(where: { $0.id == item.place }), let folder = PhoneFiles.open(place, index) else {
            throw Refusal(Self.gone)
        }
        defer { folder.stopAccessingSecurityScopedResource() }
        let file = folder.appendingPathComponent(item.key)
        let status = try? file.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
        if PhoneFiles.isRemote(file, status) { throw Refusal(Self.cloud) }
        guard FileManager.default.fileExists(atPath: file.path) else { throw Refusal(Self.gone) }
        switch item.kind {
        case "picture": return PhonePicture.upright(file, side: PhonePicture.showing)
        case "pdf":
            guard let pdf = PDFDocument(url: file), page <= pdf.pageCount else { return nil }
            return pdf.page(at: page - 1).flatMap { PhonePicture.page($0, side: PhonePicture.showing) }
        default: return nil
        }
    }

    // MARK: One queue

    private func work(_ call: CAPPluginCall, _ action: @escaping (PhoneIndex) throws -> [String: Any]) {
        queue.async {
            do { call.resolve(try action(self.index())) } catch { self.fail(call, error) }
        }
    }

    private func fail(_ call: CAPPluginCall, _ error: Error) {
        // A file that failed while the phone was locked opens again after it is unlocked.
        if error is PhoneIndex.Failure { opened = nil }
        call.reject(error.localizedDescription)
    }

    private static func folder() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Look", isDirectory: true)
    }

    /// Private to the app, readable only while the phone is unlocked and never part of a backup.
    private func index() throws -> PhoneIndex {
        if let opened { return opened }
        var folder = try Self.folder()
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: protection)
        try FileManager.default.setAttributes(protection, ofItemAtPath: folder.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let index = try PhoneIndex(file: folder.appendingPathComponent("index.sqlite"))
        opened = index
        return index
    }
}
