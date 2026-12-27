// Copyright Ayers Electronics Inc. All rights reserved.
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import zlib

/// The words of a .docx file. Only its own text parts are unpacked, in memory and up to a fixed size.
/// Macros, links, pictures and files packed inside it are never opened.
enum WordText {
    enum Failure: Error { case damaged, large }

    static let largestFile = 50 << 20
    /// All text parts together, once unpacked.
    static let largestText = 20 << 20
    private static let mostEntries = 4000

    private struct Entry {
        let name: String
        let flags: Int
        let method: Int
        let check: Int
        let packed: Int
        let size: Int
        let at: Int
    }

    static func read(_ data: Data) throws -> (text: String, part: Bool) {
        guard data.count <= largestFile else { throw Failure.large }
        let bytes = [UInt8](data)
        let texts = try entries(bytes).filter { $0.name.wholeMatch(of: #/word/(document|footnotes|endnotes|header|footer)\d*\.xml/#) != nil }
        guard texts.contains(where: { $0.name.hasPrefix("word/document") }), Set(texts.map(\.name)).count == texts.count else {
            throw Failure.damaged
        }
        guard texts.reduce(0, { $0 + $1.size }) <= largestText else { throw Failure.large }
        // The document itself comes first, then what stands around it.
        let ordered = texts.filter { $0.name.hasPrefix("word/document") } + texts.filter { !$0.name.hasPrefix("word/document") }
        let words = Words()
        for entry in ordered { try words.read(try unpack(entry, bytes)) }
        return (words.text, words.full)
    }

    // MARK: The archive

    private static func number(_ bytes: [UInt8], _ at: Int, _ size: Int) throws -> Int {
        guard at >= 0, at + size <= bytes.count else { throw Failure.damaged }
        return (0..<size).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
    }

    private static func entries(_ bytes: [UInt8]) throws -> [Entry] {
        let last = bytes.count - 22
        guard last >= 0, let end = try (max(0, last - 0xFFFF)...last).last(where: {
            try bytes[$0] == 0x50 && number(bytes, $0, 4) == 0x0605_4B50 && $0 + 22 + number(bytes, $0 + 20, 2) == bytes.count
        }) else { throw Failure.damaged }
        let count = try number(bytes, end + 10, 2)
        guard count <= mostEntries else { throw Failure.large }
        var at = try number(bytes, end + 16, 4)
        var all: [Entry] = []
        for _ in 0..<count {
            guard try number(bytes, at, 4) == 0x0201_4B50 else { throw Failure.damaged }
            let name = try number(bytes, at + 28, 2)
            let next = try at + 46 + name + number(bytes, at + 30, 2) + number(bytes, at + 32, 2)
            guard next <= end else { throw Failure.damaged }
            all.append(Entry(name: String(decoding: bytes[(at + 46)..<(at + 46 + name)], as: UTF8.self),
                             flags: try number(bytes, at + 8, 2), method: try number(bytes, at + 10, 2),
                             check: try number(bytes, at + 16, 4), packed: try number(bytes, at + 20, 4),
                             size: try number(bytes, at + 24, 4), at: try number(bytes, at + 42, 4)))
            at = next
        }
        return all
    }

    /// Unpacks into exactly the promised size, so a file that lies about it is refused, not followed.
    private static func unpack(_ entry: Entry, _ bytes: [UInt8]) throws -> Data {
        guard entry.flags & 1 == 0, try number(bytes, entry.at, 4) == 0x0403_4B50 else { throw Failure.damaged }
        let start = try entry.at + 30 + number(bytes, entry.at + 26, 2) + number(bytes, entry.at + 28, 2)
        guard start + entry.packed <= bytes.count else { throw Failure.damaged }
        let out: [UInt8]
        switch entry.method {
        case 0: out = Array(bytes[start..<(start + entry.packed)])
        case 8: out = try inflated(bytes, start, entry.packed, entry.size)
        default: throw Failure.damaged
        }
        guard out.count == entry.size, Int(crc32(0, out, uInt(out.count))) == entry.check else { throw Failure.damaged }
        return Data(out)
    }

    private static func inflated(_ bytes: [UInt8], _ start: Int, _ packed: Int, _ size: Int) throws -> [UInt8] {
        guard size > 0 else { throw Failure.damaged }
        var out = [UInt8](repeating: 0, count: size)
        var stream = z_stream()
        // Raw deflate, as a zip file holds it.
        guard inflateInit2_(&stream, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw Failure.damaged }
        defer { inflateEnd(&stream) }
        let status: Int32 = bytes.withUnsafeBufferPointer { input in
            out.withUnsafeMutableBufferPointer { output in
                guard let from = input.baseAddress, let to = output.baseAddress else { return Z_DATA_ERROR }
                stream.next_in = UnsafeMutablePointer(mutating: from + start)
                stream.avail_in = uInt(packed)
                stream.next_out = to
                stream.avail_out = uInt(size)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, Int(stream.total_out) == size else { throw Failure.damaged }
        return out
    }

    // MARK: The words

    private final class Words: NSObject, XMLParserDelegate {
        private(set) var text = ""
        /// True once the text reached its limit and the rest was left out.
        private(set) var full = false
        private var length = 0
        private var inWord = false
        private var older = 0
        private var depth = 0

        func read(_ xml: Data) throws {
            // Word never writes a document type or a zero byte, and both open the door to tricks.
            guard !xml.contains(0), xml.range(of: Data("<!DOCTYPE".utf8)) == nil else { throw Failure.damaged }
            (inWord, older, depth) = (false, 0, 0)
            let parser = XMLParser(data: xml)
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            parser.delegate = self
            // Not every system's parser reports a part that ends too soon, so what was opened must be closed.
            let whole = parser.parse() && depth == 0
            guard whole || full else { throw Failure.damaged }
            add("\n")
        }

        private func add(_ more: String) {
            guard !full else { return }
            text += more
            length += more.utf8.count
            full = length > PhoneText.largestText
        }

        private static func isWord(_ space: String?) -> Bool { space?.contains("wordprocessingml") == true }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI space: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            depth += 1
            // The same text box is often written twice, the second time for older programs.
            if name == "Fallback" { older += 1 }
            guard Self.isWord(space), older == 0 else { return }
            switch name {
            case "t": inWord = true
            case "tab": add(" ")
            case "br", "cr": add("\n")
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI space: String?, qualifiedName: String?) {
            depth -= 1
            if name == "Fallback" { older -= 1 }
            guard Self.isWord(space) else { return }
            if name == "t" { inWord = false }
            if name == "p" { add("\n") }
            if full { parser.abortParsing() }
        }

        func parser(_ parser: XMLParser, foundCharacters characters: String) {
            if inWord { add(characters) }
        }
    }
}
