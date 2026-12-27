// Copyright Ayers Electronics Inc. All rights reserved.
import UIKit
import UniformTypeIdentifiers

/// The folders the person chose, through the permission the system saved for each.
enum PhoneFiles {
    enum Kind { case pdf, picture, rich, word, text }

    /// The folder, already opened. The caller stops the access.
    static func open(_ place: PhoneIndex.Place, _ index: PhoneIndex) -> URL? {
        var stale = false
        guard let bookmark = place.bookmark, let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale),
              url.startAccessingSecurityScopedResource() else { return nil }
        if stale, let new = try? save(url) { try? index.renew(place.id, bookmark: new) }
        return url
    }

    static func save(_ folder: URL) throws -> Data {
        try folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    static func kind(_ type: UTType?) -> Kind? {
        guard let type, !type.conforms(to: .html), !type.conforms(to: .svg) else { return nil }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image) { return .picture }
        if type.conforms(to: .rtf) { return .rich }
        if type == UTType(filenameExtension: "docx") { return .word }
        return type.conforms(to: .text) ? .text : nil
    }

    /// A file whose contents are still in iCloud or another service, by the system's own marks.
    static func isRemote(_ file: URL, _ status: URLUbiquitousItemDownloadingStatus?) -> Bool {
        if status == .notDownloaded { return true }
        var info = stat()
        let dataless: UInt32 = 0x4000_0000
        return lstat(file.path, &info) == 0 && info.st_flags & dataless != 0
    }

    /// Opening a file that is not on the phone fails here, where the system would otherwise download it.
    static func withoutDownloads<T>(_ work: () throws -> T) rethrows -> T {
        let before = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, max(before, 0)) }
        return try work()
    }

    static func text(_ file: URL) throws -> String? {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        return PhoneText.decode(try handle.read(upToCount: PhoneText.largestText) ?? Data())
    }

    static func rich(_ file: URL) throws -> String {
        try NSAttributedString(url: file, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil).string
    }
}
