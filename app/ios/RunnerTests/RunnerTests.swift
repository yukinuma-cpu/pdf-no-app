import CoreText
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

#if DEBUG
/// The TrueType copies of CJK system fonts PDFium cannot read (PingFang since
/// iOS 18): build time, memory, and reuse of the cached file (AppDelegate.swift).
final class OutlineFontCacheTests: XCTestCase {
  /// The faces IosCjkFontResolver asks for (lib/pdf/font_fallback.dart).
  private static let names = [
    "PingFangSC-Regular", "STHeitiSC-Light", "HiraginoSansGB-W3",
    "PingFangTC-Regular", "STHeitiTC-Light",
  ]

  private var cacheDirectory: URL {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("system-cjk-fonts", isDirectory: true)
  }

  private func fontsToRebuild() throws -> [(name: String, font: CTFont)] {
    let fonts = Self.names.compactMap { name in
      SystemFonts.exactFont(named: name).map { (name: name, font: $0) }
    }.filter { !SystemFonts.hasDrawableOutlines($0.font) }
    if fonts.isEmpty { throw XCTSkip("No CJK system font on this OS needs rebuilding") }
    return fonts
  }

  private func cachedFiles(_ name: String) -> [URL] {
    ((try? FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path)) ?? [])
      .filter { $0.hasPrefix("\(name)-") && $0.hasSuffix(".ttf") }
      .map { cacheDirectory.appendingPathComponent($0) }
  }

  private static func modified(_ url: URL) throws -> (date: Date, size: Int) {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes[.modificationDate] as? Date ?? .distantPast, attributes[.size] as? Int ?? 0)
  }

  /// Cold build (empty cache), then a second lookup that must reuse the file.
  func testColdBuildTimeMemoryAndReuse() throws {
    try? FileManager.default.removeItem(at: cacheDirectory)
    for (name, font) in try fontsToRebuild() {
      let sampler = FootprintSampler()
      let started = Date()
      let url = try XCTUnwrap(OutlineFontBuilder.cachedFile(for: font, name: name), name)
      let cold = Date().timeIntervalSince(started)
      let (base, peak) = sampler.stop()
      let built = try Self.modified(url)

      let again = Date()
      let reused = try XCTUnwrap(OutlineFontBuilder.cachedFile(for: font, name: name))
      let warm = Date().timeIntervalSince(again)
      XCTAssertEqual(reused, url)
      XCTAssertEqual(try Self.modified(url).date, built.date, "\(name): cached file was rewritten")
      print(String(
        format: "[font-cache] %@ cold=%.0f ms warm=%.1f ms size=%.1f MB footprint=%.0f MB peak=%.0f MB (+%.0f MB) cores=%d",
        name, cold * 1000, warm * 1000, Double(built.size) / 1_048_576,
        Double(base) / 1_048_576, Double(peak) / 1_048_576, Double(peak - min(peak, base)) / 1_048_576,
        ProcessInfo.processInfo.activeProcessorCount))
      XCTAssertGreaterThan(built.size, 1_000_000, name)
      XCTAssertLessThan(warm, 0.1, "\(name): reuse must not rebuild")
      XCTAssertLessThan(cold, 30, name)
    }
  }

  /// Run by the ios-integration job in a new process after the app's own run:
  /// the file an earlier launch built must still be there and be used as is.
  func testCacheFromEarlierLaunchIsReused() throws {
    for (name, font) in try fontsToRebuild() {
      // Checked before this process looks the font up, so the file can only
      // come from an earlier launch.
      let existing = try XCTUnwrap(cachedFiles(name).first, "\(name): no cache file from the earlier launch")
      let before = try Self.modified(existing)
      let started = Date()
      let url = try XCTUnwrap(OutlineFontBuilder.cachedFile(for: font, name: name))
      let elapsed = Date().timeIntervalSince(started)
      XCTAssertEqual(url.standardizedFileURL, existing.standardizedFileURL)
      XCTAssertEqual(try Self.modified(url).date, before.date, "\(name): cached file was rewritten")
      print(String(
        format: "[font-cache] %@ reused file from earlier launch (built %@), lookup %.1f ms",
        name, ISO8601DateFormatter().string(from: before.date), elapsed * 1000))
      XCTAssertLessThan(elapsed, 0.1, name)
    }
  }
}

/// Samples the process's physical footprint (what iOS counts against the
/// memory limit) every 5 ms until stopped.
private final class FootprintSampler {
  private let lock = NSLock()
  private var running = true
  private var peak: UInt64
  private let base: UInt64

  init() {
    base = Self.footprint()
    peak = base
    let thread = Thread { [self] in
      while isRunning {
        let value = Self.footprint()
        lock.lock()
        peak = max(peak, value)
        lock.unlock()
        usleep(5_000)
      }
    }
    thread.start()
  }

  private var isRunning: Bool {
    lock.lock()
    defer { lock.unlock() }
    return running
  }

  func stop() -> (base: UInt64, peak: UInt64) {
    let last = Self.footprint()
    lock.lock()
    defer { lock.unlock() }
    running = false
    return (base, max(peak, last))
  }

  static func footprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let status = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    return status == KERN_SUCCESS ? info.phys_footprint : 0
  }
}
#endif
