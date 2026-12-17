import Foundation
import Security

// Both targets sign with the same first Keychain access group. Only preference
// and trial state markers are shared, with no recording or host-app data.
struct VoicePreferences: Sendable {
    let account: String
    static let livePreview = VoicePreferences(account: "showLiveTranscript")
    static let cohereTrial = VoicePreferences(account: "useCohereKeyboardTrial")
    static let cohereInterrupted = VoicePreferences(account: "cohereKeyboardInferenceRunning")

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.adamgb.voicekeyboard.preferences",
         kSecAttrAccount as String: account]
    }

    func isEnabled() async -> Bool {
        SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    func setEnabled(_ enabled: Bool) async -> Bool {
        if enabled {
            var item = query
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            item[kSecValueData as String] = Data([1])
            let status = SecItemAdd(item as CFDictionary, nil)
            return status == errSecSuccess || status == errSecDuplicateItem
        }
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
