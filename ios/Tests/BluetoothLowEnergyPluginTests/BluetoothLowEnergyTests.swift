import XCTest
@testable import BluetoothLowEnergyPlugin

class BluetoothLowEnergyTests: XCTestCase {

    func testAdapterStateEmitterDedupesSameValue() throws {
        var emitter = AdapterStateEmitter()
        XCTAssertTrue(emitter.shouldEmit(enabled: false))
        XCTAssertFalse(emitter.shouldEmit(enabled: false))
        XCTAssertTrue(emitter.shouldEmit(enabled: true))
        XCTAssertFalse(emitter.shouldEmit(enabled: true))
    }

    func testAdapterStateEmitterResetAllowsRepeat() throws {
        var emitter = AdapterStateEmitter()
        XCTAssertTrue(emitter.shouldEmit(enabled: true))
        XCTAssertFalse(emitter.shouldEmit(enabled: true))
        emitter.reset()
        XCTAssertTrue(emitter.shouldEmit(enabled: true))
    }

}
