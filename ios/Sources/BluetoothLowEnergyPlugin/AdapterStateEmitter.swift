import Foundation

struct AdapterStateEmitter {
    private var lastEmittedEnabled: Bool?

    mutating func shouldEmit(enabled: Bool) -> Bool {
        if lastEmittedEnabled == enabled {
            return false
        }
        lastEmittedEnabled = enabled
        return true
    }

    mutating func reset() {
        lastEmittedEnabled = nil
    }
}