import Foundation
import Security

/// API keys live in the login Keychain, never in the JSON settings file.
enum SecretKey: String, CaseIterable, Identifiable {
    case anthropic, openai, gemini, xai, mistral, deepseek, openrouter, deepgram
    var id: String { rawValue }
    var label: String {
        switch self {
        case .anthropic: "Anthropic API key"
        case .openai: "OpenAI API key"
        case .gemini: "Google Gemini API key"
        case .xai: "xAI API key"
        case .mistral: "Mistral API key"
        case .deepseek: "DeepSeek API key"
        case .openrouter: "OpenRouter API key"
        case .deepgram: "Deepgram API key"
        }
    }

    /// The model provider this key belongs to (nil for Deepgram).
    var provider: ProviderID? { ProviderID.allCases.first { $0.secretKey == self } }
}

enum Keychain {
    private static let service = "com.local.iview"

    static func get(_ key: SecretKey) -> String? {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data, let value = String(data: data, encoding: .utf8),
              !value.isEmpty else { return nil }
        return value
    }

    static func set(_ key: SecretKey, _ value: String?) {
        SecItemDelete(baseQuery(key) as CFDictionary)
        guard let value, !value.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        var query = baseQuery(key)
        query[kSecValueData as String] = Data(value.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(query as CFDictionary, nil)
    }

    private static func baseQuery(_ key: SecretKey) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key.rawValue]
    }
}
