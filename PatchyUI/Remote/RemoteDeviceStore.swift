import Foundation
import PatchyRemoteKit
import Security

/// Where the Mac keeps the iPhones and iPads it has paired with, keys included.
protocol RemoteDeviceStore: AnyObject {
    func load() -> [RemotePairedDevice]
    func save(_ devices: [RemotePairedDevice])
}

/// The real store: one generic-password item in the login Keychain holding every paired device.
/// Debug builds use their own service name, so they never touch the installed app's pairings.
final class KeychainDeviceStore: RemoteDeviceStore {
    #if DEBUG
    static let service = "com.87dash.PatchyUI.remote.debug"
    #else
    static let service = "com.87dash.PatchyUI.remote"
    #endif
    private static let account = "paired-devices"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: Self.account]
    }

    func load() -> [RemotePairedDevice] {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return [] }
        return (try? JSONDecoder().decode([RemotePairedDevice].self, from: data)) ?? []
    }

    func save(_ devices: [RemotePairedDevice]) {
        guard !devices.isEmpty else {
            SecItemDelete(query as CFDictionary)
            return
        }
        guard let data = try? JSONEncoder().encode(devices) else { return }
        let update: [String: Any] = [kSecValueData as String: data]
        if SecItemUpdate(query as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "Patchy UI: paired iPhones and iPads"
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}

/// Keeps devices in memory only: tests and demo mode.
final class MemoryDeviceStore: RemoteDeviceStore {
    var devices: [RemotePairedDevice]

    init(_ devices: [RemotePairedDevice] = []) { self.devices = devices }

    func load() -> [RemotePairedDevice] { devices }
    func save(_ devices: [RemotePairedDevice]) { self.devices = devices }
}

/// The UserDefaults keys Remote uses. Debug builds keep their own, so trying Remote in a Debug
/// build never turns it on (or moves its port) in the installed app.
enum RemoteDefaults {
    #if DEBUG
    static let enabled = "DebugRemoteEnabled"
    static let macID = "DebugRemoteMacID"
    static let port = "DebugRemotePort"
    #else
    static let enabled = "RemoteEnabled"
    static let macID = "RemoteMacID"
    static let port = "RemotePort"
    #endif
}

enum RemoteKeys {
    /// 32 random bytes, for invite secrets and device keys.
    static func random() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "No random bytes for a Remote key")
        return Data(bytes)
    }
}
