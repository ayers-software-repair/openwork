// Copyright Ayers Electronics Inc. All rights reserved.
import Foundation

/// Reads one HTTP/1.1 answer from Howland's own listener as it arrives. It understands a fixed
/// length, chunks, or an answer that ends with the connection, and refuses anything oversized.
struct HTTPReader {
    enum Event: Equatable {
        case head(status: Int, type: String)
        case body(Data)
        case end
    }

    struct Malformed: Error {}

    private enum State { case head, length(Int), chunkSize, chunk(Int), chunkEnd, trailer, untilClose, done }

    private var state = State.head
    private var buffer = Data()
    private var total = 0
    private let limit: Int

    init(limit: Int = 8 << 20) { self.limit = limit }

    mutating func feed(_ data: Data) throws -> [Event] {
        buffer.append(data)
        var events: [Event] = []
        while try step(&events) {}
        return events
    }

    /// The computer closed the connection. Only an answer without a stated length may end this way.
    mutating func close() throws -> [Event] {
        switch state {
        case .done: return []
        case .untilClose:
            state = .done
            return [.end]
        default: throw Malformed()
        }
    }

    private mutating func step(_ events: inout [Event]) throws -> Bool {
        switch state {
        case .done: return false
        case .head: return try readHead(&events)
        case .length(let left), .chunk(let left):
            guard !buffer.isEmpty else { return false }
            let part = Data(buffer.prefix(left))
            buffer = Data(buffer.dropFirst(part.count))
            try body(part, &events)
            let rest = left - part.count
            if case .chunk = state {
                state = rest == 0 ? .chunkEnd : .chunk(rest)
            } else if rest == 0 {
                finish(&events)
            } else {
                state = .length(rest)
            }
            return true
        case .untilClose:
            guard !buffer.isEmpty else { return false }
            let part = buffer
            buffer = Data()
            try body(part, &events)
            return false
        case .chunkEnd:
            guard let line = try line() else { return false }
            guard line.isEmpty else { throw Malformed() }
            state = .chunkSize
            return true
        case .chunkSize:
            guard let line = try line() else { return false }
            let digits = line.split(separator: ";", omittingEmptySubsequences: false).first.map(String.init) ?? ""
            guard !digits.isEmpty, digits.allSatisfy(\.isHexDigit), let size = Int(digits, radix: 16) else { throw Malformed() }
            state = size == 0 ? .trailer : .chunk(size)
            return true
        case .trailer:
            guard let line = try line() else { return false }
            if line.isEmpty { finish(&events) }
            return true
        }
    }

    private mutating func readHead(_ events: inout [Event]) throws -> Bool {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            guard buffer.count <= 8192 else { throw Malformed() }
            return false
        }
        guard end.lowerBound - buffer.startIndex <= 8192,
              let text = String(data: buffer[..<end.lowerBound], encoding: .utf8) else { throw Malformed() }
        buffer = Data(buffer[end.upperBound...])
        var lines = text.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ", maxSplits: 2).map(String.init)
        guard first.count >= 2, first[0] == "HTTP/1.1", let status = Int(first[1]), (200...599).contains(status) else {
            throw Malformed()
        }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { throw Malformed() }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[line[..<colon].lowercased()] = value
        }
        events.append(.head(status: status, type: headers["content-type"] ?? ""))
        if let coding = headers["transfer-encoding"] {
            guard coding.lowercased() == "chunked" else { throw Malformed() }
            state = .chunkSize
        } else if let length = headers["content-length"] {
            guard let size = Int(length), (0...limit).contains(size) else { throw Malformed() }
            state = .length(size)
            if size == 0 { finish(&events) }
        } else if status == 204 || status == 304 {
            finish(&events)
        } else {
            state = .untilClose
        }
        return true
    }

    private mutating func line() throws -> String? {
        guard let end = buffer.range(of: Data("\r\n".utf8)) else {
            guard buffer.count <= 1024 else { throw Malformed() }
            return nil
        }
        guard let text = String(data: buffer[..<end.lowerBound], encoding: .utf8) else { throw Malformed() }
        buffer = Data(buffer[end.upperBound...])
        return text
    }

    private mutating func body(_ data: Data, _ events: inout [Event]) throws {
        total += data.count
        guard total <= limit else { throw Malformed() }
        events.append(.body(data))
    }

    private mutating func finish(_ events: inout [Event]) {
        state = .done
        events.append(.end)
    }
}
