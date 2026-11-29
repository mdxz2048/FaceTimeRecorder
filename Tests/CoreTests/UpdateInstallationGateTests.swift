import XCTest

final class UpdateInstallationGateTests: XCTestCase {
    func testIdleInstallIsNotPostponed() {
        let gate = UpdateInstallationGate()
        XCTAssertFalse(gate.postponeIfRecording { XCTFail("idle callback belongs to Sparkle") })
    }
    func testRecordingPauseAndSavingCannotTriggerInstall() {
        let gate = UpdateInstallationGate()
        var calls = 0
        gate.updateRecordingState(isBusy: true)
        XCTAssertTrue(gate.postponeIfRecording { calls += 1 })
        for _ in 0..<4 { gate.updateRecordingState(isBusy: true) }
        XCTAssertEqual(calls, 0)
        gate.updateRecordingState(isBusy: false)
        XCTAssertEqual(calls, 1)
        gate.updateRecordingState(isBusy: false)
        XCTAssertEqual(calls, 1)
    }
    func testActivityThatBeginsDuringDownloadAlsoDefersRelaunch() {
        let gate = UpdateInstallationGate()
        gate.updateRecordingState(isBusy: false)
        gate.updateRecordingState(isBusy: true)
        var installed = false
        XCTAssertTrue(gate.postponeIfRecording { installed = true })
        XCTAssertFalse(installed)
        gate.updateRecordingState(isBusy: false)
        XCTAssertTrue(installed)
    }
}
