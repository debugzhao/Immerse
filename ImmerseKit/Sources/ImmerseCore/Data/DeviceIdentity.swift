import Foundation

/// A random ID for this installation, used to tell synced devices apart (which one owns a focus session).
/// Stored in UserDefaults, so it is not synced and a reinstall gets a new one.
public enum DeviceIdentity {
    static let key = "device.id"

    public static func current(defaults: UserDefaults = .standard) -> String {
        if let id = defaults.string(forKey: key) { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: key)
        return id
    }
}
