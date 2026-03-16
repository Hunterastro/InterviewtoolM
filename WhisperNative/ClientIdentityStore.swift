import Foundation

final class ClientIdentityStore {
    private let clientIDKey = "qwenRealtimeClientID"
    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    func getOrCreateClientID() -> String {
        if let existing = userDefaults.string(forKey: clientIDKey),
           !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return existing
        }

        let newValue = UUID().uuidString.lowercased()
        userDefaults.set(newValue, forKey: clientIDKey)
        return newValue
    }
}
