import Foundation
import Security

enum KeychainStore {
    private static let service = "com.quant.gatetrade.credentials"
    private static let keyAPIKey = "api_key"
    private static let keyAPISecret = "api_secret"
    private static let keyUseTestnet = "use_testnet"

    static func load() -> GateCredentials? {
        guard let apiKey = read(keyAPIKey), let apiSecret = read(keyAPISecret) else {
            return nil
        }
        let useTestnet = (read(keyUseTestnet) ?? "0") == "1"
        let creds = GateCredentials(apiKey: apiKey, apiSecret: apiSecret, useTestnet: useTestnet)
        return creds.isReady ? creds : nil
    }

    static func save(_ credentials: GateCredentials) throws {
        try write(keyAPIKey, value: credentials.apiKey.trimmingCharacters(in: .whitespacesAndNewlines))
        try write(keyAPISecret, value: credentials.apiSecret.trimmingCharacters(in: .whitespacesAndNewlines))
        try write(keyUseTestnet, value: credentials.useTestnet ? "1" : "0")
    }

    static func clear() {
        delete(keyAPIKey)
        delete(keyAPISecret)
        delete(keyUseTestnet)
    }

    private static func read(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func write(_ account: String, value: String) throws {
        delete(account)
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw GateTradeError.message("Keychain 保存失败 (\(status))")
        }
    }

    private static func delete(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
