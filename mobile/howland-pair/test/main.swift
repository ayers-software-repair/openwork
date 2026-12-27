// Copyright Ayers Electronics Inc. All rights reserved.
// Runs on Linux: swiftc ios/PairingLink.swift ios/HTTPReader.swift test/main.swift && ./main <vectors.json>
import Foundation

var failures = 0
func expect(_ condition: Bool, _ name: String) {
    if !condition {
        failures += 1
        print("FAIL \(name)")
    }
}

let file = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let vectors = try JSONSerialization.jsonObject(with: file) as! [String: Any]
let scheme = vectors["scheme"] as! String
let valid = vectors["valid"] as! [[String: Any]]
let invalid = vectors["invalid"] as! [[String: Any]]
expect(valid.count >= 4 && invalid.count >= 10, "the shared vectors are present")
for item in valid {
    let wanted = PairingLink(lan: item["lan"] as! String, tailnet: item["tailnet"] as? String, port: item["port"] as! Int,
                             fingerprint: item["fingerprint"] as! String, code: item["code"] as! String)
    expect((try? PairingLink.parse(item["uri"] as! String, scheme: scheme)) == wanted, item["name"] as! String)
}
for item in invalid {
    var reason = "accepted"
    do { _ = try PairingLink.parse(item["uri"] as! String, scheme: scheme) } catch { reason = (error as! PairingLink.Refusal).rawValue }
    expect(reason == item["reason"] as! String, "\(item["name"]!): \(reason)")
}

let id = "AAECAwQFBgcICQoLDA0ODw"
let secret = "jqg16tjyK2r-N5m-oU2JhJXH_LW5gUBw-rvmLETHfbI"
expect(PairingLink.credentialID("\(id).\(secret)") == id, "device credential")
expect(PairingLink.credentialID("\(id).\(id)") == nil, "short device secret")

/// Feeds an answer in pieces of every size, so no split point changes what is read.
func read(_ text: String, step: Int, closed: Bool = false) -> [HTTPReader.Event]? {
    var reader = HTTPReader(limit: 64)
    var all: [HTTPReader.Event] = []
    let bytes = Data(text.utf8)
    do {
        for start in stride(from: 0, to: bytes.count, by: step) {
            all += try reader.feed(Data(bytes[start..<min(start + step, bytes.count)]))
        }
        if closed { all += try reader.close() }
    } catch { return nil }
    var joined: [HTTPReader.Event] = []
    for event in all {
        if case .body(let new) = event, case .body(let old)? = joined.last {
            joined[joined.count - 1] = .body(old + new)
        } else {
            joined.append(event)
        }
    }
    return joined
}

let stream = HTTPReader.Event.head(status: 200, type: "text/event-stream")
let hello = HTTPReader.Event.body(Data("hello world".utf8))
for step in 1...80 {
    expect(read("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6;x=1\r\n world\r\n0\r\n\r\n",
                step: step) == [stream, hello, .end], "chunks in steps of \(step)")
    expect(read("HTTP/1.1 401 Unauthorized\r\ncontent-type: application/json\r\nContent-Length: 11\r\n\r\nhello world", step: step)
        == [.head(status: 401, type: "application/json"), hello, .end], "fixed length in steps of \(step)")
}
expect(read("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\nhello world", step: 7, closed: true) == [stream, hello, .end], "ends with the connection")
expect(read("HTTP/1.1 200 OK\r\nContent-Length: 20\r\n\r\nhello", step: 9, closed: true) == nil, "cut short")
expect(read("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n", step: 9, closed: true) == nil, "cut between chunks")
expect(read("HTTP/1.1 200 OK\r\nContent-Length: 65\r\n\r\n", step: 9) == nil, "too large")
expect(read("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n41\r\n" + String(repeating: "x", count: 65), step: 9) == nil, "chunks too large")
expect(read("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n-5\r\n", step: 9) == nil, "negative chunk")
expect(read("SSH-2.0-x\r\n\r\n", step: 9) == nil, "not HTTP")

print(failures == 0 ? "Phone link checks passed." : "\(failures) failed.")
exit(failures == 0 ? 0 : 1)
