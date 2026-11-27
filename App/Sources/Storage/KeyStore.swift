import Foundation
import Security

enum KeyStore {
    #if DEBUG
    static var isRunningUnitTests: Bool { NSClassFromString("XCTestCase") != nil }
    #endif
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.cwz.mac-translator.deepseek", kSecAttrAccount as String: "api-key"]
    static func read() throws -> String? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestMode") { return "ui-test-placeholder" }
        if isRunningUnitTests { return nil }
        #endif
        var attributes = query
        attributes[kSecReturnData as String] = true; attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty { return key }
        guard status == errSecItemNotFound || status == errSecSuccess else { throw AppFailure("读取系统钥匙串失败（\(status)）") }
        #if DEBUG
        let key = ProcessInfo.processInfo.environment["DEEPSEEK_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return key?.isEmpty == false ? key : nil
        #else
        return nil
        #endif
    }
    static func save(_ input: String) throws {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestMode") { return }
        if isRunningUnitTests { throw AppFailure("单元测试必须注入凭证存储") }
        #endif
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw AppFailure("删除系统钥匙串项目失败（\(status)）") }; return
        }
        let changes = [kSecValueData as String: Data(key.utf8)]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query; attributes[kSecValueData as String] = Data(key.utf8)
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw AppFailure("保存系统钥匙串失败（\(status)）") }
    }
}
