import XCTest
import integration_test
#if DEBUG
@testable import Runner
#endif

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

#if DEBUG
final class ImageConversionTests: XCTestCase {
  func testGifConvertsToJpegAndJpegBytesArePreserved() throws {
    let gif = try XCTUnwrap(Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAkQBADs="))
    let jpeg = try FileAccessChannel.normalizeImage(gif)
    XCTAssertTrue(jpeg.starts(with: [0xff, 0xd8]))
    XCTAssertEqual(try FileAccessChannel.normalizeImage(jpeg), jpeg)
  }

  func testInvalidImageIsRejected() {
    XCTAssertThrowsError(try FileAccessChannel.normalizeImage(Data([0, 1, 2])))
  }
}

final class LocalFileAccessTests: XCTestCase {
  func testDeletedContainerFileReportsNotFound() throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: directory) }
    let pdf = directory.appendingPathComponent("original file.pdf")
    try Data("PDF fixture".utf8).write(to: pdf)
    XCTAssertNoThrow(try FileAccessChannel.checkLocalFile(FileAccessChannel.appFile(pdf)))

    try files.removeItem(at: pdf)
    XCTAssertThrowsError(try FileAccessChannel.checkLocalFile(FileAccessChannel.appFile(pdf))) {
      XCTAssertEqual(($0 as? FileAccessChannel.AccessError)?.code, "not_found")
    }
  }
}

final class WriteBackRecoveryTests: XCTestCase {
  private let beforeBytes = Data("original".utf8)
  private let candidateBytes = Data("candidate".utf8)
  private let externalBytes = Data("external update".utf8)
  private enum Failure: Error { case replace, verify, rollback }

  func testPendingWriteMatchesOnlyKnownReadableContent() throws {
    try withDocuments { original, before, candidate in
      for (contents, expected) in [(beforeBytes, true), (candidateBytes, true), (externalBytes, false)] {
        try contents.write(to: original)
        XCTAssertEqual(FileAccessChannel.matchesWriteBack(
          original, original: before, candidate: candidate
        ), expected)
      }
      try FileManager.default.removeItem(at: original)
      XCTAssertFalse(FileAccessChannel.matchesWriteBack(
        original, original: before, candidate: candidate
      ))
    }
  }

  func testExportCopiesOnlyTheVerifiedBackup() throws {
    try withDocuments { backup, before, _ in
      let snapshot = backup.deletingLastPathComponent().appendingPathComponent("export.pdf")
      XCTAssertTrue(try FileAccessChannel.copyVerifiedBackup(backup, to: snapshot, expected: before))
      XCTAssertEqual(try Data(contentsOf: snapshot), beforeBytes)
      XCTAssertEqual(try Data(contentsOf: backup), beforeBytes)
      try FileManager.default.removeItem(at: snapshot)
      try externalBytes.write(to: backup)
      XCTAssertFalse(try FileAccessChannel.copyVerifiedBackup(backup, to: snapshot, expected: before))
      XCTAssertFalse(FileManager.default.fileExists(atPath: snapshot.path))
    }
  }

  func testFailedReplacementKeepsUnchangedOriginal() throws {
    try withDocuments { original, before, candidate in
      XCTAssertThrowsError(try FileAccessChannel.replaceAndVerify(
        original, before: before, candidate: candidate, backupName: "backup",
        replacementStarted: { true }, replace: { throw Failure.replace },
        verify: { _ in XCTFail("Unexpected verification") },
        rollback: { XCTFail("Unexpected rollback") }
      )) { XCTAssertEqual($0 as? Failure, .replace) }
      XCTAssertEqual(try Data(contentsOf: original), beforeBytes)
    }
  }

  func testFailedReplacementWithExternalOrUnreadableContentNeedsReview() throws {
    let possibleContents: [Data?] = [externalBytes, nil]
    for contents in possibleContents {
      try withDocuments { original, before, candidate in
        XCTAssertThrowsError(try FileAccessChannel.replaceAndVerify(
          original, before: before, candidate: candidate, backupName: "backup",
          replacementStarted: { true },
          replace: {
            if let contents = contents {
              try contents.write(to: original)
            } else {
              try FileManager.default.removeItem(at: original)
            }
            throw Failure.replace
          },
          verify: { _ in XCTFail("Unexpected verification") },
          rollback: { XCTFail("Unexpected rollback") }
        )) { XCTAssertEqual(($0 as? FileAccessChannel.AccessError)?.code, "needs_review") }
        XCTAssertEqual(try? Data(contentsOf: original), contents)
      }
    }
  }

  func testFailedVerificationKeepsExternalContent() throws {
    try withDocuments { original, before, candidate in
      XCTAssertThrowsError(try FileAccessChannel.replaceAndVerify(
        original, before: before, candidate: candidate, backupName: "backup",
        replacementStarted: { true },
        replace: {
          try candidateBytes.write(to: original)
          return original
        },
        verify: { url in
          try externalBytes.write(to: url)
          throw Failure.verify
        },
        rollback: { XCTFail("Unexpected rollback") }
      )) { XCTAssertEqual(($0 as? FileAccessChannel.AccessError)?.code, "needs_review") }
      XCTAssertEqual(try Data(contentsOf: original), externalBytes)
    }
  }

  func testFailedReplacementRollsBackOnlyTheRecognizedCandidate() throws {
    for rollbackFails in [false, true] {
      try withDocuments { original, before, candidate in
        XCTAssertThrowsError(try FileAccessChannel.replaceAndVerify(
          original, before: before, candidate: candidate, backupName: "backup",
          replacementStarted: { true },
          replace: {
            try candidateBytes.write(to: original)
            throw Failure.replace
          },
          verify: { _ in XCTFail("Unexpected verification") },
          rollback: {
            if rollbackFails { throw Failure.rollback }
            try beforeBytes.write(to: original)
          }
        )) {
          if rollbackFails {
            XCTAssertEqual(($0 as? FileAccessChannel.AccessError)?.code, "needs_review")
          } else {
            XCTAssertEqual($0 as? Failure, .replace)
          }
        }
        XCTAssertEqual(try Data(contentsOf: original), rollbackFails ? candidateBytes : beforeBytes)
      }
    }
  }

  private func withDocuments(
    _ run: (URL, FileAccessChannel.Fingerprint, FileAccessChannel.Fingerprint) throws -> Void
  ) throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: directory) }
    let original = directory.appendingPathComponent("original.pdf")
    let candidate = directory.appendingPathComponent("candidate.pdf")
    try beforeBytes.write(to: original)
    try candidateBytes.write(to: candidate)
    try run(original, FileAccessChannel.fingerprint(original), FileAccessChannel.fingerprint(candidate))
  }
}
#endif
