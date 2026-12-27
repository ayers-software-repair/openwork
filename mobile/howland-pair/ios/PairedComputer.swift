// Copyright Ayers Electronics Inc. All rights reserved.
import Foundation
import Security

/// The one computer this phone is paired with. It lives only in the phone's Keychain, on this
/// phone, readable while it is unlocked.
struct PairedComputer: Codable {
    var address: String
    var tailnet: String?
    var port: Int
    var fingerprint: String
    var credential: String
    var name: String

    var addresses: [String] { [address] + [tailnet].compactMap { $0 } }

    /// Values read back from storage are checked again before anything connects.
    var valid: Bool {
        PairingLink.isLAN(address) && (tailnet.map(PairingLink.isTailnet) ?? true) && (1...65535).contains(port)
            && PairingLink.isBase64URL(fingerprint, bytes: 32) && PairingLink.credentialID(credential) != nil
    }

    private static let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "repair.ayers.howland.paired",
        kSecAttrAccount: "computer"
    ]

    static func load() -> PairedComputer? {
        var result: CFTypeRef?
        let wanted = query.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        guard SecItemCopyMatching(wanted as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
              let saved = try? JSONDecoder().decode(PairedComputer.self, from: data), saved.valid else { return nil }
        return saved
    }

    func save() throws {
        guard valid, let data = try? JSONEncoder().encode(self) else { throw LinkError.vault }
        PairedComputer.forget()
        let item = PairedComputer.query.merging([
            kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]) { $1 }
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw LinkError.vault }
    }

    static func forget() { SecItemDelete(query as CFDictionary) }
}
