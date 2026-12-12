import XCTest

final class StartupTests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  func testColdStartup() {
    let app = XCUIApplication()
    let options = XCTMeasureOptions()
    options.iterationCount = 5
    options.invocationOptions = [.manuallyStart, .manuallyStop]

    measure(metrics: [XCTApplicationLaunchMetric(waitUntilResponsive: true)], options: options) {
      app.terminate()
      startMeasuring()
      app.launch()
      stopMeasuring()
    }
  }

  func testWarmStartup() {
    let app = XCUIApplication()
    app.launch()
    let options = XCTMeasureOptions()
    options.iterationCount = 5
    options.invocationOptions = [.manuallyStart, .manuallyStop]

    // Foreground activation retains the process and does not emit an app launch metric.
    measure(metrics: [XCTClockMetric()], options: options) {
      XCUIDevice.shared.press(.home)
      let background = NSPredicate { _, _ in
        app.state == .runningBackground || app.state == .runningBackgroundSuspended
      }
      let backgrounded = XCTNSPredicateExpectation(predicate: background, object: nil)
      XCTAssertEqual(XCTWaiter.wait(for: [backgrounded], timeout: 10), .completed)
      startMeasuring()
      app.activate()
      stopMeasuring()
      XCTAssertEqual(app.state, .runningForeground)
    }
  }
}
