import Foundation
import Security

/// Remembers completion locally and, when available, across app reinstalls on this device.
struct TutorialHistory {
    private let defaults: UserDefaults
    private let prefix: String
    private let readDeviceMarker: () -> Bool
    private let writeDeviceMarker: () -> Void

    init(defaults: UserDefaults = .standard, prefix: String = "readerTutorial",
         readDeviceMarker: (() -> Bool)? = nil,
         writeDeviceMarker: (() -> Void)? = nil) {
        self.defaults = defaults
        self.prefix = prefix
        self.readDeviceMarker = readDeviceMarker ?? Self.readKeychain
        self.writeDeviceMarker = writeDeviceMarker ?? Self.writeKeychain
    }

    /// Pending takes precedence over an existing library: an interrupted first tour
    /// can resume even if the app created library metadata during that session.
    func shouldPresent(existingLibrary: Bool) -> Bool {
        if defaults.bool(forKey: prefix + ".completed") || readDeviceMarker() { return false }
        if defaults.bool(forKey: prefix + ".pending") { return true }
        if existingLibrary {
            complete()
            return false
        }
        defaults.set(true, forKey: prefix + ".pending")
        return true
    }

    func complete() {
        defaults.set(true, forKey: prefix + ".completed")
        defaults.removeObject(forKey: prefix + ".pending")
        writeDeviceMarker()
    }

    static func forLaunch(arguments: [String] = ProcessInfo.processInfo.arguments) -> TutorialHistory? {
        #if DEBUG
        if let index = arguments.firstIndex(of: "-library-test-id"),
           arguments.indices.contains(index + 1), let id = UUID(uuidString: arguments[index + 1]) {
            guard arguments.contains("-test-tutorial") else { return nil }
            return TutorialHistory(prefix: "readerTutorial.test.\(id.uuidString)",
                                   readDeviceMarker: { false }, writeDeviceMarker: {})
        }
        #endif
        return TutorialHistory()
    }

    static func existingDefaultLibrary() -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-library-test-id") { return false }
        #endif
        guard let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                          appropriateFor: nil, create: false) else { return false }
        return FileManager.default.fileExists(atPath: support.appending(path: "PelicanReader/Library.json").path)
    }

    private static var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "io.github.xkrogen.PelicanReader.tutorial",
         kSecAttrAccount as String: "completed"]
    }

    private static func readKeychain() -> Bool {
        SecItemCopyMatching(keychainQuery as CFDictionary, nil) == errSecSuccess
    }

    private static func writeKeychain() {
        var item = keychainQuery
        item[kSecValueData as String] = Data([1])
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        // Failure is harmless: defaults still prevents repeated tours in this installation.
        SecItemAdd(item as CFDictionary, nil)
    }
}
