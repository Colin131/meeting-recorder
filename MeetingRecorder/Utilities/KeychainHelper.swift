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
