import Foundation

/// Stores API keys in UserDefaults (app-local, no keychain permission prompt)
enum KeychainHelper {

    private static let defaults = UserDefaults.standard
    private static let prefix = "com.meetingrecorder.key."

    static func saveString(_ value: String, forKey key: String) throws {
        defaults.set(value, forKey: prefix + key)
    }

    static func loadString(forKey key: String) -> String? {
        defaults.string(forKey: prefix + key)
    }

    static func delete(key: String) throws {
        defaults.removeObject(forKey: prefix + key)
    }
}

import Security

enum OpenAIKey {
    static func base(_ value: String) -> URL? {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), url.scheme == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return nil }
        return url
    }

    private static func query(_ url: URL) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "org.example.meeting-copilot.openai",
         kSecAttrAccount as String: url.absoluteString]
    }

    static func read(_ endpoint: String) -> String {
        guard let url = base(endpoint) else { return "" }
        var q = query(url)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func save(_ key: String, to url: URL) -> Bool {
        let q = query(url)
        if key.isEmpty {
            let status = SecItemDelete(q as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let fields = [kSecValueData as String: Data(key.utf8)]
        let status = SecItemUpdate(q as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            return SecItemAdd(q.merging(fields) { _, new in new } as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }
}
