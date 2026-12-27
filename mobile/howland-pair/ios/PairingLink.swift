// Copyright Ayers Electronics Inc. All rights reserved.
import Foundation

/// The setup code a computer shows, read by the shared pairing contract, version 1. The checks run
/// in the contract's order so every Howland and every platform refuses a link for the same reason.
struct PairingLink: Equatable {
    let lan: String
    let tailnet: String?
    let port: Int
    let fingerprint: String
    let code: String

    enum Refusal: String, Error {
        case size, scheme, malformed, missing, version
        case unknownField = "unknown_field"
        case address, port, encoding, order
    }

    static func parse(_ uri: String, scheme: String) throws -> PairingLink {
        let bytes = Array(uri.utf8)
        guard bytes.count <= 200 else { throw Refusal.size }
        let start = Array((scheme + "://").utf8)
        guard validScheme(scheme), bytes.starts(with: start) else { throw Refusal.scheme }
        let rest = Array(bytes.dropFirst(start.count))
        let path = Array("pair?".utf8)
        guard rest.starts(with: path) else { throw Refusal.malformed }

        var keys: [String] = []
        var fields: [String: String] = [:]
        for part in rest.dropFirst(path.count).split(separator: UInt8(ascii: "&"), omittingEmptySubsequences: false) {
            guard let equals = part.firstIndex(of: UInt8(ascii: "=")), equals > part.startIndex else {
                throw Refusal.malformed
            }
            let key = part[..<equals]
            let value = part[part.index(after: equals)...]
            guard key.allSatisfy(allowed), value.allSatisfy(allowed) else { throw Refusal.malformed }
            let name = String(decoding: key, as: UTF8.self)
            guard fields[name] == nil else { throw Refusal.malformed }
            keys.append(name)
            fields[name] = String(decoding: value, as: UTF8.self)
        }

        guard let version = fields["v"] else { throw Refusal.missing }
        guard version == "1" else { throw Refusal.version }
        let known = ["v", "h", "ts", "p", "f", "t"]
        guard keys.allSatisfy(known.contains) else { throw Refusal.unknownField }
        guard let lan = fields["h"], let port = fields["p"], let pin = fields["f"], let code = fields["t"] else {
            throw Refusal.missing
        }
        guard isLAN(lan), fields["ts"].map(isTailnet) ?? true else { throw Refusal.address }
        guard let number = Int(port), (1...65535).contains(number), String(number) == port else { throw Refusal.port }
        guard isBase64URL(pin, bytes: 32), isBase64URL(code, bytes: 16) else { throw Refusal.encoding }
        guard keys == known.filter({ fields[$0] != nil }) else { throw Refusal.order }
        return PairingLink(lan: lan, tailnet: fields["ts"], port: number, fingerprint: pin, code: code)
    }

    static func isLAN(_ text: String) -> Bool {
        guard let ip = octets(text) else { return false }
        return ip[0] == 10 || (ip[0] == 172 && (16...31).contains(ip[1])) || (ip[0] == 192 && ip[1] == 168)
    }

    static func isTailnet(_ text: String) -> Bool {
        guard let ip = octets(text) else { return false }
        return ip[0] == 100 && (64...127).contains(ip[1])
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func isBase64URL(_ text: String, bytes: Int) -> Bool {
        var padded = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while padded.count % 4 != 0 { padded += "=" }
        guard let data = Data(base64Encoded: padded), data.count == bytes else { return false }
        return base64URL(data) == text
    }

    /// A device credential is `<16-byte id>.<32-byte secret>`; returns the id.
    static func credentialID(_ credential: String) -> String? {
        let parts = credential.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, isBase64URL(parts[0], bytes: 16), isBase64URL(parts[1], bytes: 32) else { return nil }
        return parts[0]
    }

    private static func octets(_ text: String) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4 else { return nil }
        let numbers = parts.compactMap { part in Int(part).flatMap { (0...255).contains($0) && String($0) == part ? $0 : nil } }
        return numbers.count == 4 ? numbers : nil
    }

    private static func validScheme(_ scheme: String) -> Bool {
        let bytes = Array(scheme.utf8)
        guard let first = bytes.first, bytes.count <= 32, lower(first) else { return false }
        return bytes.allSatisfy { lower($0) || digit($0) || [UInt8(ascii: "+"), UInt8(ascii: "."), UInt8(ascii: "-")].contains($0) }
    }

    private static func lower(_ byte: UInt8) -> Bool { (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) }
    private static func digit(_ byte: UInt8) -> Bool { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) }
    private static func allowed(_ byte: UInt8) -> Bool {
        lower(byte) || digit(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
            || [UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: ":"), UInt8(ascii: "-")].contains(byte)
    }
}
