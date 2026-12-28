import Foundation
import GoatdCore
import Security

/// Keeps the pairing code in the login keychain. It is as powerful as a
/// password, so it does not go in the preferences file.
enum PairingCodeStore {
    private static let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "com.megalath.goatd.input-sharing",
        kSecAttrAccount: "pairing-code",
    ]

    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)" }
    }

    /// The saved code, or a new one the first time. macOS may ask the user, so
    /// do not call this on the main thread.
    static func load() throws -> PairingCode {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            if let data = result as? Data, let code = PairingCode(String(decoding: data, as: UTF8.self)) { return code }
        case errSecItemNotFound: break
        default: throw Failure(status: status)
        }
        let code = PairingCode.random()
        try save(code)
        return code
    }

    static func save(_ code: PairingCode) throws {
        let data = Data(code.text.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging([kSecValueData: data, kSecAttrLabel: "Goatd pairing code"]) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}
