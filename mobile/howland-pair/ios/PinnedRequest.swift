// Copyright Ayers Electronics Inc. All rights reserved.
import CryptoKit
import Foundation
import Network
import Security

enum LinkError: LocalizedError {
    case pin, unavailable, stopped, answer, link, version, unpaired, vault
    case refused(String)

    var errorDescription: String? {
        switch self {
        case .pin:
            return "The computer at this address is not the one you paired with. Show a new code on the main computer."
        case .unavailable:
            return "Howland is unavailable. Wake the main computer, open Howland, check sharing and allow Howland to use your local network."
        case .stopped: return "Stopped."
        case .answer: return "Unexpected response from Howland."
        case .link: return "This is not a Howland pairing code. Show a new one on the main computer."
        case .version: return "Update Howland on this phone to use this code."
        case .unpaired: return "This device is no longer paired. Ask the owner to show a new code."
        case .vault: return "The phone could not save the connection. Unlock the phone and try again."
        case .refused(let reason): return reason
        }
    }
}

/// One request over TLS 1.3 to one private address. The certificate's fingerprint replaces public
/// certificate and host name trust, and nothing is sent until it matches. With no fingerprint the
/// request only reports the one it sees and closes.
final class PinnedRequest {
    typealias Event = HTTPReader.Event

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let message: Data
    private let onEvent: (Event) -> Void
    private var onEnd: ((Error?) -> Void)?
    private var reader = HTTPReader()
    private(set) var connected = false

    private(set) var seen: String?

    init(address: String, port: Int, pin: String?, queue: DispatchQueue, message: Data,
         onEvent: @escaping (Event) -> Void, onEnd: @escaping (Error?) -> Void) {
        self.queue = queue
        self.message = message
        self.onEvent = onEvent
        self.onEnd = onEnd
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        // These are private addresses. A proxy setting on the phone must never see them.
        parameters.preferNoProxies = true
        connection = NWConnection(host: NWEndpoint.Host(address), port: NWEndpoint.Port(rawValue: UInt16(port))!, using: parameters)
        sec_protocol_options_set_verify_block(options, { [weak self] _, trust, complete in
            let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate]
            guard let self, let leaf = chain?.first else { return complete(false) }
            let found = PairingLink.base64URL(Data(SHA256.hash(data: SecCertificateCopyData(leaf) as Data)))
            self.seen = found
            complete(found == pin)
            if found != pin { self.finish(LinkError.pin) }
        }, queue)
    }

    func start(connectWithin: TimeInterval, finishWithin: TimeInterval) {
        connection.stateUpdateHandler = { [weak self] state in self?.changed(state) }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + connectWithin) { [weak self] in
            if self?.connected == false { self?.finish(LinkError.unavailable) }
        }
        queue.asyncAfter(deadline: .now() + finishWithin) { [weak self] in self?.finish(LinkError.unavailable) }
    }

    func cancel() { queue.async { self.finish(LinkError.stopped) } }

    private func changed(_ state: NWConnection.State) {
        switch state {
        case .ready:
            connected = true
            connection.send(content: message, completion: .contentProcessed { [weak self] error in
                if error != nil { self?.finish(LinkError.unavailable) }
            })
            receive()
        case .waiting(.posix(.ECONNREFUSED)), .failed:
            finish(LinkError.unavailable)
        default:
            // Waiting also covers the first question about using the local network.
            break
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32 << 10) { [weak self] data, _, closed, error in
            guard let self, self.onEnd != nil else { return }
            do {
                if let data { try self.deliver(self.reader.feed(data)) }
                guard self.onEnd != nil else { return }
                if closed { try self.deliver(self.reader.close()) }
            } catch {
                return self.finish(closed ? LinkError.unavailable : LinkError.answer)
            }
            if closed || error != nil { self.finish(LinkError.unavailable) } else { self.receive() }
        }
    }

    private func deliver(_ events: [Event]) {
        for event in events where onEnd != nil {
            if event == .end { finish(nil) } else { onEvent(event) }
        }
    }

    private func finish(_ error: Error?) {
        guard let end = onEnd else { return }
        onEnd = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        end(error)
    }

    static func message(_ route: String, address: String, port: Int, body: Data? = nil, credential: String? = nil) -> Data {
        var head = [
            "\(body == nil ? "GET" : "POST") /pair/v1/\(route) HTTP/1.1", "Host: \(address):\(port)",
            "User-Agent: Howland", "Connection: close"
        ]
        if let credential { head.append("Authorization: Bearer \(credential)") }
        if let body { head += ["Content-Type: application/json", "Content-Length: \(body.count)"] }
        return Data((head.joined(separator: "\r\n") + "\r\n\r\n").utf8) + (body ?? Data())
    }
}
