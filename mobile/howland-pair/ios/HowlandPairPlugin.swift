// Copyright Ayers Electronics Inc. All rights reserved.
import Capacitor
import Foundation

/// The page's only way to the paired computer. It names an action; it never receives the address
/// book, certificate or credential, and cannot choose where a request goes.
@objc(HowlandPairPlugin)
public class HowlandPairPlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "HowlandPairPlugin"
    public let jsName = "HowlandPair"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "status", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "inspect", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "pair", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "open", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "stop", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "forget", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "scan", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "request", returnType: CAPPluginReturnCallback),
        CAPPluginMethod(name: "cancel", returnType: CAPPluginReturnPromise)
    ]

    private struct Approval: Decodable {
        let v: Int
        let device_id: String
        let credential: String
    }

    private struct Device: Decodable {
        let device_id: String
        let name: String
    }

    // Every request and every change to these two happens on this one queue.
    private let queue = DispatchQueue(label: "repair.ayers.howland.pair")
    private var setup: PinnedRequest?
    private var requests: [String: PinnedRequest] = [:]

    override public func load() {
        NotificationCenter.default.addObserver(self, selector: #selector(opened(_:)), name: .capacitorOpenURL, object: nil)
        if let url = ApplicationDelegateProxy.shared.lastURL { offer(url) }
    }

    @objc private func opened(_ note: Notification) {
        if let url = (note.object as? [String: Any])?["url"] as? URL { offer(url) }
    }

    private func offer(_ url: URL) {
        guard (try? PairingLink.parse(url.absoluteString, scheme: "howland")) != nil else { return }
        notifyListeners("link", data: ["link": url.absoluteString], retainUntilConsumed: true)
    }

    @objc func status(_ call: CAPPluginCall) {
        let saved = PairedComputer.load()
        call.resolve(["paired": saved != nil, "address": saved?.address ?? ""])
    }

    @objc func inspect(_ call: CAPPluginCall) {
        guard let address = call.getString("address"), let port = call.getInt("port"),
              PairingLink.isLAN(address) || PairingLink.isTailnet(address), (1...65535).contains(port) else {
            return call.reject("Enter the address and port shown on the main computer.")
        }
        queue.async {
            self.setup?.cancel()
            var request: PinnedRequest?
            request = PinnedRequest(address: address, port: port, pin: nil, queue: self.queue, message: Data(),
                                    onEvent: { _ in }, onEnd: { error in
                if let pin = request?.seen { call.resolve(["pin": pin]) } else { self.fail(call, error) }
                if self.setup === request { self.setup = nil }
                request = nil
            })
            self.setup = request
            request?.start(connectWithin: 20, finishWithin: 25)
        }
    }

    @objc func pair(_ call: CAPPluginCall) {
        let name = (call.getString("name") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 64 else { return call.reject("Give this phone a short name first.") }
        let link: PairingLink
        do {
            link = try PairingLink.parse(call.getString("link") ?? "", scheme: "howland")
        } catch {
            return fail(call, (error as? PairingLink.Refusal) == .version ? LinkError.version : LinkError.link)
        }
        guard let body = try? JSONSerialization.data(withJSONObject: ["v": 1, "code": link.code, "name": name, "platform": "ios"]) else {
            return fail(call, LinkError.link)
        }
        let addresses = [link.lan] + [link.tailnet].compactMap { $0 }
        queue.async {
            self.fetch("exchange", addresses, link.port, link.fingerprint, body, nil, connect: 20, finish: 150) { result in
                do {
                    let (status, data) = try result.get()
                    guard status == 200 else { throw LinkError.refused(self.reason(status)) }
                    guard let answer = try? JSONDecoder().decode(Approval.self, from: data), answer.v == 1,
                          PairingLink.credentialID(answer.credential) == answer.device_id else { throw LinkError.answer }
                    let computer = PairedComputer(address: link.lan, tailnet: link.tailnet, port: link.port,
                                                  fingerprint: link.fingerprint, credential: answer.credential, name: name)
                    try computer.save()
                    self.check(computer, call)
                } catch { self.fail(call, error) }
            }
        }
    }

    @objc func open(_ call: CAPPluginCall) {
        guard let computer = PairedComputer.load() else { return fail(call, LinkError.unpaired) }
        queue.async { self.check(computer, call) }
    }

    @objc func stop(_ call: CAPPluginCall) {
        queue.async { self.setup?.cancel() }
        call.resolve()
    }

    @objc func forget(_ call: CAPPluginCall) {
        PairedComputer.forget()
        queue.async { self.requests.values.forEach { $0.cancel() } }
        call.resolve()
    }

    @objc func scan(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            let scanner = CodeScanner { link in call.resolve(link.map { ["link": $0] } ?? [:]) }
            scanner.modalPresentationStyle = .fullScreen
            self.bridge?.viewController?.present(scanner, animated: true)
        }
    }

    @objc func request(_ call: CAPPluginCall) {
        guard let id = call.getString("id"), let text = call.getString("body"), text.utf8.count <= 96 << 10 else {
            return call.reject("The message is too long.")
        }
        guard let computer = PairedComputer.load() else { return fail(call, LinkError.unpaired) }
        call.keepAlive = true
        queue.async { self.send(call, id, computer, computer.addresses, Data(text.utf8)) }
    }

    @objc func cancel(_ call: CAPPluginCall) {
        let id = call.getString("id") ?? ""
        queue.async { self.requests[id]?.cancel() }
        call.resolve()
    }

    // MARK: One queue

    private func send(_ call: CAPPluginCall, _ id: String, _ computer: PairedComputer, _ addresses: [String], _ body: Data) {
        guard let address = addresses.first else { return end(call, id, LinkError.unavailable) }
        var answered = false
        let request = PinnedRequest(
            address: address, port: computer.port, pin: computer.fingerprint, queue: queue,
            message: PinnedRequest.message("workspace", address: address, port: computer.port, body: body, credential: computer.credential),
            onEvent: { event in
                switch event {
                case .head(let status, let type):
                    answered = true
                    if status == 401 { PairedComputer.forget() }
                    call.resolve(["status": status, "type": type])
                case .body(let data): call.resolve(["data": data.base64EncodedString()])
                case .end: break
                }
            },
            onEnd: { [weak self] error in
                guard let self else { return }
                // Only a computer that never answered at this address is tried at its other one.
                if case .unavailable? = error as? LinkError, !answered, self.requests[id]?.connected == false, addresses.count > 1 {
                    self.send(call, id, computer, Array(addresses.dropFirst()), body)
                } else {
                    self.end(call, id, error)
                }
            })
        requests[id] = request
        request.start(connectWithin: addresses.count > 1 ? 3 : 8, finishWithin: 11 * 60)
    }

    private func end(_ call: CAPPluginCall, _ id: String, _ error: Error?) {
        requests[id] = nil
        call.keepAlive = false
        if let error { fail(call, error) } else { call.resolve(["end": true]) }
        bridge?.releaseCall(call)
    }

    private func check(_ computer: PairedComputer, _ call: CAPPluginCall) {
        fetch("device", computer.addresses, computer.port, computer.fingerprint, nil, computer.credential, connect: 8, finish: 15) { result in
            do {
                let (status, data) = try result.get()
                if status == 401 {
                    PairedComputer.forget()
                    throw LinkError.unpaired
                }
                guard status == 200, let device = try? JSONDecoder().decode(Device.self, from: data),
                      device.device_id == PairingLink.credentialID(computer.credential) else { throw LinkError.answer }
                call.resolve(["address": computer.address, "name": device.name])
            } catch { self.fail(call, error) }
        }
    }

    /// Collects one small answer, trying the second address only when the first never connected.
    private func fetch(_ route: String, _ addresses: [String], _ port: Int, _ pin: String, _ body: Data?, _ credential: String?,
                       connect: TimeInterval, finish: TimeInterval, done: @escaping (Result<(Int, Data), Error>) -> Void) {
        guard let address = addresses.first else { return done(.failure(LinkError.unavailable)) }
        setup?.cancel()
        var status = 0
        var answer = Data()
        var request: PinnedRequest?
        request = PinnedRequest(
            address: address, port: port, pin: pin, queue: queue,
            message: PinnedRequest.message(route, address: address, port: port, body: body, credential: credential),
            onEvent: { event in
                if case .head(let code, _) = event { status = code }
                if case .body(let data) = event, answer.count + data.count <= 4096 { answer.append(data) }
            },
            onEnd: { error in
                let connected = request?.connected ?? false
                if self.setup === request { self.setup = nil }
                request = nil
                if case .unavailable? = error as? LinkError, !connected, addresses.count > 1 {
                    self.fetch(route, Array(addresses.dropFirst()), port, pin, body, credential, connect: connect, finish: finish, done: done)
                } else if let error {
                    done(.failure(error))
                } else {
                    done(.success((status, answer)))
                }
            })
        setup = request
        request?.start(connectWithin: connect, finishWithin: finish)
    }

    private func reason(_ status: Int) -> String {
        switch status {
        case 401, 410: return "This pairing code is no longer valid. Show a new one."
        case 403: return "The main computer declined this connection."
        case 408: return "The approval timed out. Show a new pairing code."
        default: return "The main computer could not complete this request."
        }
    }

    private func fail(_ call: CAPPluginCall, _ error: Error?) {
        call.reject(error?.localizedDescription ?? "Howland is unavailable.")
    }
}
