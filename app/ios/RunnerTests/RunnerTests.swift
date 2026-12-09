import XCTest
import integration_test

/// Flutter の integration_test を XCTest として実行する（Firebase Test Lab の iOS 実機用）。
/// どの Dart テストを含めるかは `flutter build ios --config-only <エントリ>` で決まる。
final class RunnerTests: XCTestCase {
  func testIntegrationTests() {
    var failures: [String] = []
    var count = 0
    FLTIntegrationTestRunner().testIntegrationTest { selector, success, message in
      count += 1
      if !success {
        failures.append("\(NSStringFromSelector(selector)): \(message ?? "")")
      }
    }
    XCTAssertGreaterThan(count, 0, "integration_test の結果が 1 件もありません")
    XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
  }
}
