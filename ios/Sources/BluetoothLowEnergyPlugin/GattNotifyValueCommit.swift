import Foundation

enum GattNotifyValueCommit {
    static func valueToStore(afterNotifySucceeded previousValue: Data?, newValue: Data, notifySucceeded: Bool) -> Data? {
        if notifySucceeded {
            return newValue
        }
        return previousValue
    }
}
