#if DEBUG && targetEnvironment(simulator)
import StoreKit
import StoreKitTest
import XCTest
@testable import Runner

final class StoreKitRefundTests: XCTestCase {
  private let productID = "remove_ads"

  func testPurchaseAndRefundAreReportedByEntitlementQuery() async throws {
    guard #available(iOS 17, *) else {
      XCTFail("Run StoreKitRefundTests on an iOS 17 or newer simulator.")
      return
    }
    let session = try makeSession()
    defer { session.clearTransactions() }

    let purchase = try await session.buyProduct(identifier: productID)
    try await assertSummary(["active": true, "revoked": false, "unverified": false])
    await purchase.finish()

    let transactionID = try XCTUnwrap(UInt(exactly: purchase.id))
    try session.refundTransaction(identifier: transactionID)
    try await assertSummary(["active": false, "revoked": true, "unverified": false])
  }

  func testMissingTransactionsDoNotReportRevocation() async throws {
    let session = try makeSession()
    defer { session.clearTransactions() }

    let summary = await EntitlementsChannel.summary(productId: productID)
    XCTAssertEqual(summary, ["active": false, "revoked": false, "unverified": false])
  }

  private func makeSession() throws -> SKTestSession {
    let configuration = try XCTUnwrap(
      Bundle(for: StoreKitRefundTests.self)
        .url(forResource: "StoreKitRefund", withExtension: "storekit"))
    let session = try SKTestSession(contentsOf: configuration)
    session.resetToDefaultState()
    session.disableDialogs = true
    session.clearTransactions()
    return session
  }

  private func assertSummary(
    _ expected: [String: Bool], file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    // StoreKit may update the cached transactions asynchronously after a test operation.
    var summary = await EntitlementsChannel.summary(productId: productID)
    for _ in 0..<40 {
      if summary == expected { return }
      try await Task.sleep(nanoseconds: 250_000_000)
      summary = await EntitlementsChannel.summary(productId: productID)
    }
    XCTAssertEqual(summary, expected, file: file, line: line)
  }
}
#endif
