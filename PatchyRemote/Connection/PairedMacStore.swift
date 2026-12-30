import Foundation
import PatchyRemoteKit
import Security

/// The paired Macs, each with its key, in this device's Keychain. One generic-password item per Mac
/// (account = the Mac's ID), readable only on this device after its first unlock and never synced
/// to iCloud. Keys are never logged.
enum PairedMacStore {
    private static let service = "com.87dash.PatchyRemote.pairedMac"

    static func load() -> [RemotePairedMac] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [Data] else { return [] }
        return items.compactMap { try? JSONDecoder().decode(RemotePairedMac.self, from: $0) }
            .sorted { $0.macName.localizedStandardCompare($1.macName) == .orderedAscending }
    }

    @discardableResult
    static func save(_ mac: RemotePairedMac) -> Bool {
        guard let data = try? JSONEncoder().encode(mac) else { return false }
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: mac.macID.uuidString,
        ]
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(match as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = match
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecAttrSynchronizable as String] = false
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func remove(_ macID: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: macID.uuidString,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// This device's identity towards every Mac: a random ID made on first use. Not secret (the key is),
/// so it lives in UserDefaults.
enum DeviceIdentity {
    private static let key = "RemoteDeviceID"

    static var id: UUID {
        if let text = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: text) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }
}
