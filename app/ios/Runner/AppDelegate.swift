import AVFoundation
import AppTrackingTransparency
import CoreText
import CryptoKit
import Darwin
import Flutter
import ImageIO
import StoreKit
import UIKit
import UniformTypeIdentifiers
import Vision
import VisionKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var fileAccess: FileAccessChannel?
  private var entitlements: EntitlementsChannel?
  private var tracking: FlutterMethodChannel?
  private var systemFonts: FlutterMethodChannel?
  private var pendingIncomingURLBatches: [[URL]] = []

  func receiveIncomingURLs(_ urls: [URL]) {
    guard !urls.isEmpty else { return }
    if let fileAccess = fileAccess {
      fileAccess.receiveIncomingURLs(urls)
    } else {
      pendingIncomingURLBatches.append(urls)
    }
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PdfNoAppFileAccess")
    if let registrar = registrar {
      let channel = FileAccessChannel(messenger: registrar.messenger())
      fileAccess = channel
      registerOcr(messenger: registrar.messenger())
      let incoming = pendingIncomingURLBatches
      pendingIncomingURLBatches.removeAll()
      incoming.forEach(channel.receiveIncomingURLs)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PdfNoAppEntitlements") {
      entitlements = EntitlementsChannel(messenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PdfNoAppTracking") {
      let channel = FlutterMethodChannel(name: "pdfnoapp/tracking", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        Self.handleTracking(call, result: result)
      }
      tracking = channel
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PdfNoAppSystemFonts") {
      let channel = FlutterMethodChannel(name: "pdfnoapp/system_fonts", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        SystemFonts.handle(call, result: result)
      }
      systemFonts = channel
    }
  }

  private static func handleTracking(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "status" || call.method == "request" else {
      result(FlutterMethodNotImplemented)
      return
    }

    let defaults = UserDefaults.standard
    let requestedKey = "adsTrackingAuthorizationRequested"
    let status = ATTrackingManager.trackingAuthorizationStatus
    guard status == .notDetermined else {
      result(trackingStatusName(status))
      return
    }
    guard !defaults.bool(forKey: requestedKey) else {
      result("alreadyRequested")
      return
    }
    guard UIApplication.shared.applicationState == .active else {
      result("inactive")
      return
    }
    guard call.method == "request" else {
      result("notDetermined")
      return
    }

    defaults.set(true, forKey: requestedKey)
    ATTrackingManager.requestTrackingAuthorization { status in
      DispatchQueue.main.async {
        result(trackingStatusName(status))
      }
    }
  }

  private static func trackingStatusName(_ status: ATTrackingManager.AuthorizationStatus) -> String {
    switch status {
    case .authorized: return "authorized"
    case .denied: return "denied"
    case .restricted: return "restricted"
    case .notDetermined: return "notDetermined"
    @unknown default: return "unknown"
    }
  }
}

private func registerOcr(messenger: FlutterBinaryMessenger) {
  let channel = FlutterMethodChannel(name: "pdfnoapp/ocr", binaryMessenger: messenger)
  let queue = DispatchQueue(label: "pdfnoapp.ocr", qos: .userInitiated)
  channel.setMethodCallHandler { call, result in
    guard call.method == "availability" || call.method == "recognize" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard #available(iOS 16, *) else {
      if call.method == "availability" {
        result(["state": "unavailable", "reason": "unsupportedOs"])
      } else {
        result(FlutterError(
          code: "unavailable", message: "日本語 OCR を使うには iOS 16 以降が必要です。", details: nil))
      }
      return
    }
    if call.method == "availability" {
      result(["state": "ready"])
      return
    }
    guard let png = call.arguments as? FlutterStandardTypedData, !png.data.isEmpty
    else {
      result(FlutterError(code: "invalid_image", message: "ページ画像が必要です。", details: nil))
      return
    }
    queue.async {
      let response: Any
      do {
        response = ["blocks": try recognizeText(png: png.data)]
      } catch {
        response = FlutterError(
          code: "ocr_failed", message: "画像を読み込めないか、日本語 OCR に失敗しました。", details: nil)
      }
      DispatchQueue.main.async { result(response) }
    }
  }
}

@available(iOS 16, *)
private func recognizeText(png: Data) throws -> [[String: Any]] {
  // Keep the stored pixel orientation, matching the Android adapter.
  guard let image = UIImage(data: png)?.cgImage else {
    throw CocoaError(.fileReadCorruptFile)
  }
  let request = VNRecognizeTextRequest()
  request.revision = VNRecognizeTextRequestRevision3
  request.recognitionLevel = .accurate
  request.recognitionLanguages = ["ja-JP", "en-US"]
  try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
  return (request.results ?? []).compactMap { observation in
    guard let candidate = observation.topCandidates(1).first else { return nil }
    let corners = [observation.topLeft, observation.topRight,
                   observation.bottomRight, observation.bottomLeft].map { point in
      [Double(point.x) * Double(image.width), (1 - Double(point.y)) * Double(image.height)]
    }
    return [
      "text": candidate.string,
      "corners": corners,
      "confidence": Double(candidate.confidence),
      "direction": "unknown",
    ]
  }
}

/// Reads StoreKit 2's locally cached, signed transactions. Neither call asks
/// for an Apple ID sign-in (unlike AppStore.sync()).
final class EntitlementsChannel {
  private let channel: FlutterMethodChannel

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "pdfnoapp/entitlements", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      if call.method == "sync" {
        Task { @MainActor in
          do {
            try await AppStore.sync()
            result(true)
          } catch StoreKitError.userCancelled {
            result(false)
          } catch {
            result(FlutterError(code: "sync_failed", message: nil, details: nil))
          }
        }
        return
      }
      if call.method == "verifyTip" || call.method == "finishTip" {
        let finish = call.method == "finishTip"
        guard let args = call.arguments as? [String: String],
          let product = args["productId"], let id = args["transactionId"]
        else {
          result(finish ? false as Any : "missing")
          return
        }
        Task { @MainActor in
          for await entry in Transaction.unfinished {
            guard case .verified(let transaction) = entry,
              transaction.productID == product, String(transaction.id) == id,
              !finish || transaction.productType == .consumable
            else { continue }
            if finish {
              await transaction.finish()
              result(true)
            } else {
              result(transaction.revocationDate == nil ? "verified" : "revoked")
            }
            return
          }
          result(finish ? false as Any : "missing")
        }
        return
      }
      guard call.method == "productTransactions",
        let productId = (call.arguments as? [String: Any])?["productId"] as? String
      else {
        result(FlutterMethodNotImplemented)
        return
      }
      Task {
        let summary = await Self.summary(productId: productId)
        await MainActor.run { result(summary) }
      }
    }
  }

  /// active: a verified, unrevoked current entitlement for the product.
  /// revoked: a verified transaction for the product whose revocationDate is set.
  /// unverified: any transaction for the product that failed verification.
  static func summary(productId: String) async -> [String: Bool] {
    var active = false
    var revoked = false
    var unverified = false
    for await entry in Transaction.currentEntitlements {
      switch entry {
      case .verified(let transaction) where transaction.productID == productId:
        if transaction.revocationDate == nil { active = true } else { revoked = true }
      case .unverified(let transaction, _) where transaction.productID == productId:
        unverified = true
      default:
        break
      }
    }
    for await entry in Transaction.all {
      switch entry {
      case .verified(let transaction) where transaction.productID == productId:
        if transaction.revocationDate != nil { revoked = true }
      case .unverified(let transaction, _) where transaction.productID == productId:
        unverified = true
      default:
        break
      }
    }
    return ["active": active, "revoked": revoked, "unverified": unverified]
  }
}

final class FileAccessChannel: NSObject, UIDocumentPickerDelegate,
  UIAdaptivePresentationControllerDelegate, VNDocumentCameraViewControllerDelegate
{
  struct AccessError: Error {
    let code: String
    let message: String

    init(_ code: String, _ message: String) {
      self.code = code
      self.message = message
    }
  }

  struct Fingerprint: Equatable, Codable {
    let size: UInt64
    let sha256: String
  }

  private struct WriteBackMetadata: Codable {
    let documentKey: String
    let original: Fingerprint
    let candidate: Fingerprint
  }

  private struct Access {
    let url: URL
    let scoped: Bool

    func close() {
      if scoped { url.stopAccessingSecurityScopedResource() }
    }
  }

  private static let io = DispatchQueue(label: "pdfnoapp.file_access")
  private static let reads = DispatchQueue(label: "pdfnoapp.file_reads", attributes: .concurrent)
  private static let readSlots = DispatchSemaphore(value: 2)
  private let handlesLock = NSLock()
  private static let maxIncomingDocuments = 20
  private static let sharedCacheMaxAge: TimeInterval = 7 * 24 * 60 * 60
  private let channel: FlutterMethodChannel
  private let incomingChannel: FlutterMethodChannel
  private var pendingIncoming: [[String: Any]] = []
  private var incomingListening = false
  private let defaults = UserDefaults.standard
  private let files = FileManager.default
  private let prefix = "ios-bookmark:"
  private var handles: [String: Access] = [:]
  private var pickerResult: FlutterResult?
  private var scanResult: FlutterResult?
  private var exporting = false
  private var pickingImages = false

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "pdfnoapp/file_access", binaryMessenger: messenger)
    incomingChannel = FlutterMethodChannel(name: "pdfnoapp/incoming", binaryMessenger: messenger)
    super.init()
    incomingChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self, call.method == "takePending" else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.incomingListening = true
      let pending = self.pendingIncoming
      self.pendingIncoming.removeAll()
      result(pending)
    }
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "io_error", message: "File access unavailable", details: nil))
        return
      }
      self.handle(call, result: result)
    }
    Self.io.async { self.cleanupSharedCache() }
  }

  deinit {
    handles.values.forEach { $0.close() }
  }

  func receiveIncomingURLs(_ urls: [URL]) {
    Self.io.async {
      var items = urls.prefix(Self.maxIncomingDocuments).map { url -> [String: Any] in
        do {
          return try self.incomingDocument(url)
        } catch let error as AccessError {
          return ["errorCode": error.code]
        } catch {
          return ["errorCode": "shared_copy_failed"]
        }
      }
      if urls.count > Self.maxIncomingDocuments {
        items.append(["errorCode": "limit_exceeded"])
      }
      DispatchQueue.main.async { self.publishIncoming(items) }
    }
  }

  private func publishIncoming(_ items: [[String: Any]]) {
    if incomingListening {
      incomingChannel.invokeMethod("incoming", arguments: items)
    } else {
      pendingIncoming.append(contentsOf: items)
    }
  }

  private func cleanupSharedCache() {
    guard let directory = try? sharedCacheDirectory(),
      let files = try? self.files.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]
      )
    else { return }
    let cutoff = Date().addingTimeInterval(-Self.sharedCacheMaxAge)
    for file in files {
      guard let values = try? file.resourceValues(
        forKeys: [.contentModificationDateKey, .isRegularFileKey]
      ), values.isRegularFile == true,
        let modified = values.contentModificationDate, modified < cutoff
      else { continue }
      try? self.files.removeItem(at: file)
    }
  }

  private func sharedCacheDirectory() throws -> URL {
    let directory = try files.url(
      for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
    ).appendingPathComponent("shared-in", isDirectory: true)
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func incomingDocument(_ url: URL) throws -> [String: Any] {
    guard url.isFileURL else { throw Self.permissionLost() }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    if scoped && !url.pathComponents.contains("Inbox") {
      let needsDownload = try prepareIncomingFile(url)
      try requirePdf(url)
      if needsDownload {
        let copy = try copyIncoming(url)
        return [
          "documentKey": copy.absoluteString,
          "displayName": url.lastPathComponent,
          "mimeType": "application/pdf",
          "readOnly": true,
        ]
      }
      do {
        let id = UUID().uuidString
        defaults.set(try bookmark(url), forKey: "bm:" + id)
        let writable = (try? url.resourceValues(forKeys: [.isWritableKey]).isWritable) == true
        var item: [String: Any] = [
          "documentKey": prefix + id,
          "displayName": url.lastPathComponent,
          "mimeType": "application/pdf",
          "readOnly": !writable,
        ]
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
          item["size"] = size
        }
        return item
      } catch {
        let copy = try copyIncoming(url)
        return [
          "documentKey": copy.absoluteString,
          "displayName": url.lastPathComponent,
          "mimeType": "application/pdf",
          "readOnly": true,
        ]
      }
    }
    guard let local = try? Self.appFile(url) else { throw Self.permissionLost() }
    _ = try prepareIncomingFile(local)
    try requirePdf(local)
    let copy = try copyIncoming(local)
    return [
      "documentKey": copy.absoluteString,
      "displayName": url.lastPathComponent,
      "mimeType": "application/pdf",
      "readOnly": true,
    ]
  }

  private func requirePdf(_ url: URL) throws {
    var coordinationError: NSError?
    var readError: Error?
    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
      do {
        guard try readable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
          throw AccessError("not_found", "Shared file is unavailable")
        }
        let handle = try FileHandle(forReadingFrom: readable)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 1024) ?? Data()
        guard data.range(of: Data("%PDF-".utf8)) != nil else {
          throw AccessError("not_pdf", "Shared file is not a PDF")
        }
      } catch {
        readError = error
      }
    }
    if let error = readError ?? coordinationError { throw error }
  }

  private func prepareIncomingFile(_ url: URL) throws -> Bool {
    guard let values = try? url.resourceValues(
      forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
    ) else { return false }
    let needsDownload = values.isUbiquitousItem == true &&
      values.ubiquitousItemDownloadingStatus != URLUbiquitousItemDownloadingStatus.current
    if needsDownload { try files.startDownloadingUbiquitousItem(at: url) }
    return needsDownload
  }

  private func copyIncoming(_ source: URL) throws -> URL {
    let directory = try sharedCacheDirectory()
    let destination = directory.appendingPathComponent(UUID().uuidString + ".pdf")
    var coordinationError: NSError?
    var copyResult: Result<Void, Error>?
    NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { readable in
      copyResult = Result {
        let attributes = try? self.files.attributesOfItem(atPath: readable.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value
        try self.ensureCacheSpace(directory, needed: size)
        guard self.files.createFile(atPath: destination.path, contents: nil) else {
          throw AccessError("shared_copy_failed", "共有されたPDFをコピーできませんでした。")
        }
        do {
          let input = try FileHandle(forReadingFrom: readable)
          let output = try FileHandle(forWritingTo: destination)
          defer {
            try? input.close()
            try? output.close()
          }
          while let data = try input.read(upToCount: 64 * 1024), !data.isEmpty {
            try self.ensureCacheSpace(directory, needed: Int64(data.count))
            try output.write(contentsOf: data)
          }
        } catch {
          try? self.files.removeItem(at: destination)
          throw error
        }
      }
    }
    if let coordinationError = coordinationError { throw coordinationError }
    guard let copyResult = copyResult else {
      throw AccessError("shared_copy_failed", "共有されたPDFをコピーできませんでした。")
    }
    do {
      try copyResult.get()
      try files.setAttributes([.posixPermissions: 0o400], ofItemAtPath: destination.path)
      return destination
    } catch {
      try? files.removeItem(at: destination)
      throw error
    }
  }

  private func ensureCacheSpace(_ directory: URL, needed: Int64?) throws {
    let volumeAvailable = try? directory.resourceValues(
      forKeys: [.volumeAvailableCapacityForImportantUsageKey]
    ).volumeAvailableCapacityForImportantUsage
    let fileSystem = try files.attributesOfFileSystem(forPath: directory.path)
    let available = volumeAvailable ?? (fileSystem[.systemFreeSize] as? NSNumber)?.int64Value
    if let available = available {
      let fileTooLarge = needed.map { $0 > available } ?? false
      if available <= 0 || fileTooLarge {
        throw AccessError("insufficient_storage", "共有PDFを保存する空き容量がありません。")
      }
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "pickPdfs":
      pick(multiple: arguments["multiple"] as? Bool ?? true, result: result)
    case "pickImages":
      pick(multiple: true, type: .image, result: result)
    case "scanImages":
      scan(result)
    case "openCameraSettings":
      guard let url = URL(string: UIApplication.openSettingsURLString) else {
        result(Self.flutterError(AccessError("scan_settings", "設定を開けませんでした。")))
        return
      }
      UIApplication.shared.open(url) { opened in
        result(opened ? nil : Self.flutterError(AccessError("scan_settings", "設定を開けませんでした。")))
      }
    case "exportPdf":
      do {
        let path = try string("sourcePath", in: arguments)
        guard path.hasPrefix("/") else { throw AccessError("io_error", "Expected an absolute path") }
        let source = try Self.appFile(URL(fileURLWithPath: path))
        try checkFile(source)
        presentPicker(UIDocumentPickerViewController(forExporting: [source], asCopy: true),
                      exporting: true, result: result)
      } catch {
        result(Self.flutterError(error))
      }
    case "close":
      runIO(result) {
        let handle = try self.string("handleId", in: arguments)
        self.handlesLock.lock()
        let access = self.handles.removeValue(forKey: handle)
        self.handlesLock.unlock()
        access?.close()
        return nil
      }
    case "excludeFromBackup":
      runIO(result) {
        let path = try self.string("path", in: arguments)
        guard path.hasPrefix("/") else { throw AccessError("io_error", "Expected an absolute path") }
        var url = try Self.appFile(URL(fileURLWithPath: path))
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        return nil
      }
    case "persistedDocumentKeys":
      runIO(result) {
        self.defaults.dictionaryRepresentation().compactMap { key, value in
          guard key.hasPrefix("bm:"), value is Data,
            UUID(uuidString: String(key.dropFirst(3))) != nil
          else { return nil as String? }
          return self.prefix + key.dropFirst(3)
        }.sorted()
      }
    case "openForRead":
      do {
        let key = try string("documentKey", in: arguments)
        if key.hasPrefix(prefix) {
          guard Self.readSlots.wait(timeout: .now()) == .success else {
            throw AccessError("provider_busy", "File provider workers are busy")
          }
          runIO(result, queue: Self.reads) {
            defer { Self.readSlots.signal() }
            return try self.open(key)
          }
        } else {
          runIO(result) { try self.open(key) }
        }
      } catch {
        result(Self.flutterError(error))
      }
    case "isAccessible", "canWrite", "writeBack", "recoverWriteBack", "forget":
      runIO(result) {
        let key = try self.string("documentKey", in: arguments)
        switch call.method {
        case "isAccessible":
          guard let access = try? self.checkedRead(key) else { return false }
          access.close()
          return true
        case "canWrite":
          if self.isReadOnlySharedCache(key) { return false }
          guard let access = try? self.acquire(key) else { return false }
          defer { access.close() }
          return (try? access.url.resourceValues(forKeys: [.isWritableKey]).isWritable) == true
        case "writeBack":
          let path = try self.string("sourcePath", in: arguments)
          try self.writeBack(key, sourcePath: path, expectedOriginal: arguments["expectedOriginal"] as? String)
        case "forget":
          try self.requireResolved(key)
          if key.hasPrefix("file:"), let url = URL(string: key) {
            let directory = try self.sharedCacheDirectory()
            if url.standardizedFileURL.path.hasPrefix(directory.path + "/"),
              self.files.fileExists(atPath: url.path)
            {
              let file = try Self.appFile(url)
              try self.files.removeItem(at: file)
            }
          } else {
            self.defaults.removeObject(forKey: try self.storageKey(key))
          }
        case "recoverWriteBack":
          return try self.recoverWriteBack(key)
        default:
          break
        }
        return nil
      }
    case "copyWriteBackBackup":
      runIO(result) {
        let key = try self.string("documentKey", in: arguments)
        let path = try self.string("directory", in: arguments)
        let directory = try Self.appFile(URL(fileURLWithPath: path, isDirectory: true))
        return try self.copyWriteBackBackup(key, to: directory)
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func string(_ key: String, in arguments: [String: Any]) throws -> String {
    guard let value = arguments[key] as? String else {
      throw AccessError("io_error", "Missing " + key)
    }
    return value
  }

  private func runIO(
    _ result: @escaping FlutterResult, queue: DispatchQueue = FileAccessChannel.io,
    _ operation: @escaping () throws -> Any?
  ) {
    queue.async {
      let response: Any?
      do {
        response = try operation()
      } catch {
        response = Self.flutterError(error)
      }
      DispatchQueue.main.async { result(response) }
    }
  }

  private static func flutterError(_ error: Error) -> FlutterError {
    if let failure = error as? AccessError {
      return FlutterError(code: failure.code, message: failure.message, details: nil)
    }
    let failure = error as NSError
    var code = "io_error"
    if failure.domain == NSCocoaErrorDomain {
      switch failure.code {
      case NSFileNoSuchFileError, NSFileReadNoSuchFileError: code = "not_found"
      case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: code = "permission_lost"
      case NSUserCancelledError: code = "cancelled"
      default: break
      }
    } else if failure.domain == NSPOSIXErrorDomain {
      switch failure.code {
      case Int(ENOENT): code = "not_found"
      case Int(EACCES), Int(EPERM): code = "permission_lost"
      default: break
      }
    }
    return FlutterError(code: code, message: failure.localizedDescription, details: nil)
  }

  private func pick(multiple: Bool, type: UTType = .pdf, result: @escaping FlutterResult) {
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [type], asCopy: false)
    picker.allowsMultipleSelection = multiple
    presentPicker(picker, exporting: false, images: type == .image, result: result)
  }

  private func presentPicker(_ picker: UIDocumentPickerViewController, exporting: Bool,
                             images: Bool = false,
                             result: @escaping FlutterResult) {
    guard pickerResult == nil, scanResult == nil, let presenter = Self.activePresenter() else {
      result(FlutterError(code: "io_error", message: "PDF picker unavailable", details: nil))
      return
    }
    picker.delegate = self
    picker.presentationController?.delegate = self
    pickerResult = result
    self.exporting = exporting
    self.pickingImages = images
    presenter.present(picker, animated: true)
  }

  private static func activePresenter() -> UIViewController? {
    guard let window = UIApplication.shared.connectedScenes
        .compactMap({ $0 as? UIWindowScene })
        .filter({ $0.activationState == .foregroundActive })
        .compactMap({ $0.windows.first(where: { $0.isKeyWindow }) }).first,
      var presenter = window.rootViewController
    else {
      return nil
    }
    while let presented = presenter.presentedViewController { presenter = presented }
    return presenter
  }

  private func scan(_ result: @escaping FlutterResult) {
    guard pickerResult == nil, scanResult == nil, let presenter = Self.activePresenter() else {
      result(Self.flutterError(AccessError("scan_busy", "スキャン画面を開けませんでした。")))
      return
    }
    guard VNDocumentCameraViewController.isSupported else {
      result(Self.flutterError(AccessError("scan_unavailable", "この端末は書類のスキャンに対応していません。")))
      return
    }
    scanResult = result
    let showCamera: (Bool) -> Void = { granted in
      guard granted else {
        self.scanResult = nil
        result(Self.flutterError(AccessError("scan_permission", "カメラへのアクセスが許可されていません。")))
        return
      }
      guard presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil,
        !presenter.isBeingDismissed
      else {
        self.scanResult = nil
        result(Self.flutterError(AccessError("scan_failed", "スキャン画面を開けませんでした。")))
        return
      }
      let camera = VNDocumentCameraViewController()
      camera.delegate = self
      camera.modalPresentationStyle = .fullScreen
      presenter.present(camera, animated: true)
    }
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      showCamera(true)
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .video) { granted in
        DispatchQueue.main.async { showCamera(granted) }
      }
    default:
      showCamera(false)
    }
  }

  private func finishScan(
    _ controller: VNDocumentCameraViewController, operation: @escaping () throws -> Any?
  ) {
    guard let result = scanResult else { return }
    controller.delegate = nil
    controller.dismiss(animated: true) {
      self.runIO({ response in
        self.scanResult = nil
        result(response)
      }, operation)
    }
  }

  func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
    finishScan(controller) { throw AccessError("cancelled", "スキャンをキャンセルしました。") }
  }

  func documentCameraViewController(
    _ controller: VNDocumentCameraViewController, didFailWithError error: Error
  ) {
    finishScan(controller) { throw AccessError("scan_failed", "書類をスキャンできませんでした。") }
  }

  func documentCameraViewController(
    _ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan
  ) {
    finishScan(controller) {
      guard scan.pageCount > 0 else {
        throw AccessError("scan_failed", "スキャン結果を受け取れませんでした。")
      }
      guard scan.pageCount <= 50 else {
        throw AccessError("image_limit", "PDFに変換できるのは50ページまでです。")
      }
      var remaining = 64 * 1024 * 1024
      return try (0..<scan.pageCount).map { index -> [String: Any] in
        try autoreleasepool {
          guard let jpeg = scan.imageOfPage(at: index).jpegData(compressionQuality: 0.92) else {
            throw AccessError("scan_failed", "スキャン画像をJPEGに変換できませんでした。")
          }
          remaining -= jpeg.count
          guard remaining >= 0 else {
            throw AccessError("image_too_large", "スキャン画像の合計サイズが大きすぎます。")
          }
          return [
            "displayName": "スキャン \(index + 1).jpg",
            "bytes": FlutterStandardTypedData(bytes: jpeg),
          ]
        }
      }
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    cancelPicker()
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    cancelPicker()
  }

  private func cancelPicker() {
    let result = pickerResult
    pickerResult = nil
    exporting = false
    pickingImages = false
    result?(FlutterError(code: "cancelled", message: "No PDF selected", details: nil))
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let result = pickerResult else { return }
    pickerResult = nil
    if exporting {
      exporting = false
      if urls.isEmpty {
        result(FlutterError(code: "cancelled", message: "No destination selected", details: nil))
      } else {
        result(nil)
      }
      return
    }
    let images = pickingImages
    pickingImages = false
    runIO(result) {
      guard !urls.isEmpty else { throw AccessError("cancelled", "No PDF selected") }
      if images { return try Self.readImages(urls) }
      let selected = try urls.map { url -> (String, Data, [String: Any]) in
        guard url.startAccessingSecurityScopedResource() else {
          throw Self.permissionLost()
        }
        defer { url.stopAccessingSecurityScopedResource() }
        let id = UUID().uuidString
        let bookmark = try self.bookmark(url)
        var document: [String: Any] = [
          "documentKey": self.prefix + id,
          "displayName": url.lastPathComponent,
        ]
        if let values = try? url.resourceValues(forKeys: [.nameKey, .fileSizeKey]) {
          if let name = values.name { document["displayName"] = name }
          if let size = values.fileSize { document["size"] = size }
        }
        return (id, bookmark, document)
      }
      for (id, data, _) in selected { self.defaults.set(data, forKey: "bm:" + id) }
      return selected.map { $0.2 }
    }
  }

  private static func readImages(_ urls: [URL]) throws -> [[String: Any]] {
    guard urls.count <= 50 else { throw AccessError("image_limit", "画像は50枚まで選択できます。") }
    var inputRemaining = 64 * 1024 * 1024
    var outputRemaining = inputRemaining
    return try urls.map { url in
      try autoreleasepool {
        guard url.startAccessingSecurityScopedResource() else { throw permissionLost() }
        defer { url.stopAccessingSecurityScopedResource() }
        var coordinationError: NSError?
        var readResult: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
          readResult = Result {
            let handle = try FileHandle(forReadingFrom: readable)
            defer { try? handle.close() }
            var data = Data()
            while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
              inputRemaining -= chunk.count
              guard inputRemaining >= 0 else { throw AccessError("image_too_large", "画像が大きすぎます。") }
              data.append(chunk)
            }
            return data
          }
        }
        if let coordinationError = coordinationError { throw coordinationError }
        guard let readResult = readResult else { throw AccessError("io_error", "画像を読み込めませんでした。") }
        let bytes = try normalizeImage(readResult.get())
        outputRemaining -= bytes.count
        guard outputRemaining >= 0 else { throw AccessError("image_too_large", "画像が大きすぎます。") }
        return ["displayName": url.lastPathComponent, "bytes": FlutterStandardTypedData(bytes: bytes)]
      }
    }
  }

  static func normalizeImage(_ data: Data) throws -> Data {
    if data.starts(with: [0xff, 0xd8]) || data.starts(with: [0x89, 80, 78, 71, 13, 10, 26, 10]) {
      return data
    }
    let invalid = AccessError("image_decode", "画像を読み込めませんでした。")
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
          let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
          let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
          width > 0, height > 0 else { throw invalid }
    guard width <= 12_582_912 / height else { throw AccessError("image_too_large", "画像が大きすぎます。") }
    guard let image = UIImage(data: data) else { throw invalid }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    return UIGraphicsImageRenderer(size: image.size, format: format).jpegData(withCompressionQuality: 0.92) { context in
      let rect = CGRect(origin: .zero, size: image.size)
      context.cgContext.setFillColor(UIColor.white.cgColor)
      context.cgContext.fill(rect)
      image.draw(in: rect)
    }
  }

  private static func permissionLost() -> AccessError {
    AccessError("permission_lost", "PDF access expired. Select the PDF again.")
  }

  private func storageKey(_ key: String) throws -> String {
    let id = String(key.dropFirst(prefix.count))
    guard key.hasPrefix(prefix), UUID(uuidString: id) != nil else {
      throw Self.permissionLost()
    }
    return "bm:" + id
  }

  private func bookmark(_ url: URL) throws -> Data {
    try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
  }

  private static func canonicalAppPath(_ url: URL) throws -> URL {
    if let path = realpath(url.path, nil) {
      defer { free(path) }
      return URL(fileURLWithPath: String(cString: path))
    }
    let error = errno
    if error != ENOENT {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(error), userInfo: nil)
    }

    // realpath needs an existing path. Resolve the parent of a missing entry,
    // but do not treat a dangling symlink as a new file inside the container.
    let parent = url.deletingLastPathComponent()
    guard parent.path != url.path, !parent.path.isEmpty,
      (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) == nil
    else { throw AccessError("not_found", "File does not exist") }
    return try canonicalAppPath(parent).appendingPathComponent(url.lastPathComponent)
  }

  static func appFile(_ url: URL) throws -> URL {
    let outsideContainer = AccessError("permission_lost", "Path must be in the app container")
    guard url.isFileURL, (url.host ?? "").isEmpty else { throw outsideContainer }
    let home = try canonicalAppPath(URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL)
    let standardized = url.standardizedFileURL
    let canonical: URL
    do {
      canonical = try canonicalAppPath(standardized)
    } catch let failure as NSError
      where failure.domain == NSPOSIXErrorDomain &&
        (failure.code == Int(EACCES) || failure.code == Int(EPERM)) {
      // Retry the missing leaf lookup through its canonical container parent.
      // lstat checks the leaf itself so a symlink cannot be mistaken for absence.
      if let parent = try? canonicalAppPath(standardized.deletingLastPathComponent()),
        parent.path == home.path || parent.path.hasPrefix(home.path + "/") {
        let leaf = parent.appendingPathComponent(standardized.lastPathComponent)
        var metadata = stat()
        if lstat(leaf.path, &metadata) != 0 && errno == ENOENT {
          throw AccessError("not_found", "PDF does not exist")
        }
      }
      throw failure
    }
    guard canonical.path.hasPrefix(home.path + "/") else {
      throw outsideContainer
    }
    return canonical
  }

  private func isReadOnlySharedCache(_ key: String) -> Bool {
    guard key.hasPrefix("file:"), let url = URL(string: key),
      let cache = try? files.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        .appendingPathComponent("shared-in", isDirectory: true)
    else { return false }
    return url.standardizedFileURL.path.hasPrefix(cache.standardizedFileURL.path + "/")
  }

  private func acquire(_ key: String) throws -> Access {
    if key.hasPrefix("file:"), let url = URL(string: key) {
      return Access(url: try Self.appFile(url), scoped: false)
    }
    let storedKey = try storageKey(key)
    guard let data = defaults.data(forKey: storedKey) else { throw Self.permissionLost() }
    var stale = false
    guard let url = try? URL(
      resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil,
      bookmarkDataIsStale: &stale
    ), url.startAccessingSecurityScopedResource() else { throw Self.permissionLost() }
    do {
      if stale { defaults.set(try bookmark(url), forKey: storedKey) }
      return Access(url: url, scoped: true)
    } catch {
      url.stopAccessingSecurityScopedResource()
      throw error
    }
  }

  private func checkedRead(_ key: String) throws -> Access {
    let access = try acquire(key)
    do {
      if access.scoped {
        let values = try? access.url.resourceValues(
          forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        )
        if values?.isUbiquitousItem == true,
           values?.ubiquitousItemDownloadingStatus == .notDownloaded {
          try? FileManager.default.startDownloadingUbiquitousItem(at: access.url)
          throw AccessError("download_required", "Download the PDF before retrying.")
        }
        var coordinationError: NSError?
        var readError: Error?
        NSFileCoordinator().coordinate(readingItemAt: access.url, options: [],
                                       error: &coordinationError) { url in
          do { try self.checkFile(url) } catch { readError = error }
        }
        if let error = readError ?? coordinationError { throw error }
      } else {
        try Self.checkLocalFile(access.url)
      }
      return access
    } catch {
      access.close()
      throw error
    }
  }

  private func checkFile(_ url: URL) throws {
    guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
      throw AccessError("not_found", "PDF does not exist")
    }
    try FileHandle(forReadingFrom: url).close()
  }

  static func checkLocalFile(_ url: URL) throws {
    // appFile has already checked the container boundary. Use the filesystem's
    // errno here so missing files and denied access remain distinguishable.
    var metadata = stat()
    guard stat(url.path, &metadata) == 0 else {
      let error = errno
      if error == ENOENT {
        throw AccessError("not_found", "PDF does not exist")
      }
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(error), userInfo: nil)
    }
    guard metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
      throw AccessError("not_found", "PDF does not exist")
    }
    try FileHandle(forReadingFrom: url).close()
  }

  private func open(_ key: String) throws -> [String: String] {
    let access: Access
    do {
      access = try checkedRead(key)
    } catch let error as AccessError where error.code == "not_found" && isReadOnlySharedCache(key) {
      throw AccessError("shared_copy_missing", "Shared PDF copy does not exist")
    }
    let handle = UUID().uuidString
    handlesLock.lock()
    handles[handle] = access
    handlesLock.unlock()
    return ["path": access.url.path, "handleId": handle]
  }

  static func fingerprint(_ url: URL) throws -> Fingerprint {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var size: UInt64 = 0
    var digest = SHA256()
    while let data = try handle.read(upToCount: 64 * 1024), !data.isEmpty {
      digest.update(data: data)
      size += UInt64(data.count)
    }
    return Fingerprint(size: size, sha256: hex(digest.finalize()))
  }

  private static func hex(_ digest: SHA256.Digest) -> String {
    digest.map { String(format: "%02x", $0) }.joined()
  }

  private func writeBackSupport() throws -> URL {
    try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                  appropriateFor: nil, create: true)
  }

  private func backupDirectory(_ key: String, in support: URL) -> URL {
    let id = Self.hex(SHA256.hash(data: Data(key.utf8)))
    return support.appendingPathComponent("writeback-" + id, isDirectory: true)
  }

  private func readWriteBackMetadata(_ key: String, in directory: URL) -> WriteBackMetadata? {
    let metadataURL = directory.appendingPathComponent("metadata.json")
    if let data = try? Data(contentsOf: metadataURL),
      let metadata = try? JSONDecoder().decode(WriteBackMetadata.self, from: data),
      metadata.documentKey == key {
      return metadata
    }
    return nil
  }

  private func hasPendingWrite(_ key: String) throws -> Bool {
    let support = try writeBackSupport()
    let directory = backupDirectory(key, in: support)
    // A missing or damaged manifest cannot authorize clearing a known backup.
    if files.fileExists(atPath: directory.path) { return true }
    // Legacy UUID directories have no key. Keep access while any legacy original remains.
    return try files.contentsOfDirectory(at: support, includingPropertiesForKeys: nil).contains { url in
      let name = url.lastPathComponent
      return name.hasPrefix("writeback-") &&
        UUID(uuidString: String(name.dropFirst("writeback-".count))) != nil &&
        files.fileExists(atPath: url.appendingPathComponent("original.pdf").path)
    }
  }

  private func recoverWriteBack(_ key: String) throws -> String? {
    guard try hasPendingWrite(key) else { return nil }
    let support = try writeBackSupport()
    let directory = backupDirectory(key, in: support)
    guard let metadata = readWriteBackMetadata(key, in: directory),
          let access = try? acquire(key)
    else { return "needs_review" }
    defer { access.close() }

    var matches = false
    func inspect(_ url: URL) {
      matches = Self.matchesWriteBack(url, original: metadata.original, candidate: metadata.candidate)
    }
    if access.scoped {
      var error: NSError?
      NSFileCoordinator().coordinate(readingItemAt: access.url, options: [],
                                     error: &error, byAccessor: inspect)
      if error != nil { return "needs_review" }
    } else {
      inspect(access.url)
    }
    guard matches else { return "needs_review" }
    do {
      try files.removeItem(at: directory)
    } catch {
      return "needs_review"
    }
    return try hasPendingWrite(key) ? "needs_review" : nil
  }

  static func matchesWriteBack(_ url: URL, original: Fingerprint, candidate: Fingerprint) -> Bool {
    guard let current = try? fingerprint(url) else { return false }
    return current == original || current == candidate
  }

  private func copyWriteBackBackup(_ key: String, to directory: URL) throws -> Bool {
    let pending = backupDirectory(key, in: try writeBackSupport())
    let backup = pending.appendingPathComponent("original.pdf")
    guard let metadata = readWriteBackMetadata(key, in: pending) else { return false }
    let snapshot = directory.appendingPathComponent("original-backup.pdf")
    return try Self.copyVerifiedBackup(backup, to: snapshot, expected: metadata.original)
  }

  static func copyVerifiedBackup(_ backup: URL, to snapshot: URL, expected: Fingerprint) throws -> Bool {
    guard (try? fingerprint(backup)) == expected else { return false }
    try FileManager.default.copyItem(at: backup, to: snapshot)
    return try fingerprint(snapshot) == expected
  }

  private func requireResolved(_ key: String) throws {
    if try hasPendingWrite(key) {
      throw AccessError("needs_review", "The PDF and its write-back backup need review")
    }
  }

  private func writeBack(_ key: String, sourcePath: String, expectedOriginal: String?) throws {
    if isReadOnlySharedCache(key) {
      throw AccessError("read_only", "Shared PDF copies cannot be overwritten")
    }
    try requireResolved(key)
    guard sourcePath.hasPrefix("/") else { throw AccessError("io_error", "Expected an absolute path") }
    let source = try Self.appFile(URL(fileURLWithPath: sourcePath))
    try checkFile(source)
    let base = try expectedOriginal.map { try Self.appFile(URL(fileURLWithPath: $0)) }
    let expected = try base.map { try Self.fingerprint($0) }
    let candidate = try Self.fingerprint(source)
    let access = try acquire(key)
    defer { access.close() }
    guard (try? access.url.resourceValues(forKeys: [.isWritableKey]).isWritable) == true else {
      throw AccessError("read_only", "Shared PDF does not allow write access")
    }
    if !access.scoped {
      try save(access.url, key: key, source: source, expected: expected, candidate: candidate,
               coordinated: false)
      return
    }
    var coordinationError: NSError?
    var replaceError: Error?
    NSFileCoordinator().coordinate(writingItemAt: access.url, options: [],
                                   error: &coordinationError) { url in
      do {
        try self.save(url, key: key, source: source, expected: expected, candidate: candidate,
                      coordinated: true)
      } catch {
        replaceError = error
      }
    }
    if let error = replaceError ?? coordinationError { throw error }
  }

  private func save(
    _ original: URL, key: String, source: URL, expected: Fingerprint?, candidate: Fingerprint,
    coordinated: Bool
  ) throws {
    try checkFile(original)
    let before = try Self.fingerprint(original)
    if let expected = expected, before != expected {
      throw AccessError("original_changed", "The original PDF changed during editing")
    }

    let support = try writeBackSupport()
    var backupDirectory = self.backupDirectory(key, in: support)
    try files.createDirectory(at: backupDirectory, withIntermediateDirectories: false)
    let backup = backupDirectory.appendingPathComponent("original.pdf")
    var keepBackup = false
    defer {
      if !keepBackup { try? files.removeItem(at: backupDirectory) }
    }
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try backupDirectory.setResourceValues(values)
    let metadataURL = backupDirectory.appendingPathComponent("metadata.json")
    let metadata = WriteBackMetadata(documentKey: key, original: before, candidate: candidate)
    try JSONEncoder().encode(metadata).write(to: metadataURL, options: .atomic)
    try synchronize(metadataURL)
    try synchronize(backupDirectory, directory: true)
    try synchronize(support, directory: true)
    try files.copyItem(at: original, to: backup)
    try synchronize(backup)
    guard try Self.fingerprint(backup) == before else {
      throw AccessError("original_changed", "The original PDF changed during editing")
    }
    try synchronize(backupDirectory, directory: true)

    var replacementStarted = false
    do {
      try Self.replaceAndVerify(
        original, before: before, candidate: candidate,
        backupName: backupDirectory.lastPathComponent,
        replacementStarted: { replacementStarted },
        replace: {
          try self.replace(original, with: source, expected: candidate, coordinated: coordinated) {
            guard try Self.fingerprint(original) == before else {
              throw AccessError("original_changed", "The original PDF changed during editing")
            }
            replacementStarted = true
          }
        },
        verify: { try Self.verifySaved($0, expected: candidate) },
        rollback: {
          let restored = try self.replace(original, with: backup, expected: before,
                                          coordinated: coordinated) {
            guard try Self.fingerprint(original) == candidate else {
              throw AccessError("original_changed", "The PDF changed before rollback")
            }
          }
          try Self.verifySaved(restored, expected: before)
        }
      )
    } catch let error as AccessError where error.code == "needs_review" {
      keepBackup = true
      throw error
    }
  }

  static func replaceAndVerify(
    _ original: URL, before: Fingerprint, candidate: Fingerprint, backupName: String,
    replacementStarted: () -> Bool, replace: () throws -> URL, verify: (URL) throws -> Void,
    rollback: () throws -> Void
  ) throws {
    let destination: URL
    do {
      destination = try replace()
    } catch {
      let writeError = error
      guard replacementStarted() else { throw writeError }
      let current = try? fingerprint(original)
      if current == before { throw writeError }
      guard current == candidate else {
        throw AccessError("needs_review", "Replacement failed. Backup kept in " + backupName)
      }
      do {
        try rollback()
      } catch {
        throw AccessError("needs_review", "Rollback failed. Backup kept in " + backupName)
      }
      throw writeError
    }
    do {
      try verify(destination)
    } catch {
      throw AccessError("needs_review", "Saved PDF could not be verified. Backup kept in " + backupName)
    }
  }

  private func synchronize(_ url: URL, directory: Bool = false) throws {
    let fd = Darwin.open(url.path, O_RDONLY)
    guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    defer { _ = Darwin.close(fd) }
    if Darwin.fsync(fd) != 0 {
      let failure = errno
      if directory && (failure == EINVAL || failure == EROFS || failure == ENOTSUP) { return }
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure))
    }
  }

  private static func verifySaved(_ url: URL, expected: Fingerprint) throws {
    guard (try? fingerprint(url)) == expected else {
      throw AccessError("verify_failed", "Saved bytes did not match the source")
    }
  }

  private func replace(
    _ original: URL, with source: URL, expected: Fingerprint, coordinated: Bool,
    beforeReplace: () throws -> Void
  ) throws -> URL {
    let directory = coordinated
      ? try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                      appropriateFor: original, create: true)
      : original.deletingLastPathComponent()
    let name = ".writeback-" + UUID().uuidString + ".tmp"
    let temporary = directory.appendingPathComponent(name)
    defer {
      try? files.removeItem(at: coordinated ? directory : temporary)
    }
    try files.copyItem(at: source, to: temporary)
    try synchronize(temporary)
    try Self.verifySaved(temporary, expected: expected)
    try beforeReplace()
    if coordinated {
      return try files.replaceItemAt(original, withItemAt: temporary) ?? original
    }
    if rename(temporary.path, original.path) != 0 {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    return original
  }
}

/// Supplies CJK system fonts for PDF text set in fonts the PDF does not embed.
/// PDFium has no CJK glyphs of its own, so the Dart side registers these as substitutes.
enum SystemFonts {
  static func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let args = call.arguments as? [String: Any], let name = args["name"] as? String else {
      result(FlutterError(code: "args", message: "name is required", details: nil))
      return
    }
    switch call.method {
    case "fontFile":
      // A rebuild runs for seconds; .utility keeps the UI and raster threads
      // ahead of it (CI saw >1 s frames at .userInitiated on all cores).
      DispatchQueue.global(qos: .utility).async {
        var path: String?
        if let font = SystemFonts.exactFont(named: name) {
          if SystemFonts.hasDrawableOutlines(font) {
            path = SystemFonts.fileURL(font)?.path
          } else {
            // Outlines PDFium cannot read (PingFang since iOS 18): rebuild them.
            path = OutlineFontBuilder.cachedFile(for: font, name: name)?.path
          }
        }
        DispatchQueue.main.async { result(path) }
      }
    case "hasFont":
      result(font(named: name) != nil)
    case "fontInfo":
      // Why a candidate was not used, for the [fonts] log.
      let raw = CTFontCreateWithName(name as CFString, 12, nil)
      let actual = CTFontCopyPostScriptName(raw) as String
      let url = (CTFontCopyAttribute(raw, kCTFontURLAttribute) as? URL)?.lastPathComponent ?? "-"
      result("actual=\(actual) file=\(url) tables=\(tableTags(raw).joined(separator: ","))")
    case "fontData":
      DispatchQueue.global(qos: .userInitiated).async {
        let data = SystemFonts.font(named: name).flatMap(SystemFonts.sfntData)
        DispatchQueue.main.async {
          result(data.map { FlutterStandardTypedData(bytes: $0) })
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// The exact face, never CoreText's substitute for an unknown name, and only
  /// when its glyphs are TrueType or CFF outlines that PDFium (FreeType) can draw.
  /// Faces stored in other outline formats are skipped so the next candidate is tried.
  private static func font(named name: String) -> CTFont? {
    guard let font = exactFont(named: name), hasDrawableOutlines(font) else { return nil }
    return font
  }

  /// The exact face, never CoreText's substitute for an unknown name.
  static func exactFont(named name: String) -> CTFont? {
    let font = CTFontCreateWithName(name as CFString, 12, nil)
    let actual = CTFontCopyPostScriptName(font) as String
    return actual == name ? font : nil
  }

  private static func tableTags(_ font: CTFont) -> [String] {
    guard let tagArray = CTFontCopyAvailableTables(font, CTFontTableOptions(rawValue: 0)) else { return [] }
    return (0..<CFArrayGetCount(tagArray)).map { index in
      let tag = UInt32(UInt(bitPattern: CFArrayGetValueAtIndex(tagArray, index)))
      return String(bytes: [UInt8(tag >> 24), UInt8((tag >> 16) & 0xff), UInt8((tag >> 8) & 0xff), UInt8(tag & 0xff)], encoding: .ascii) ?? "?"
    }
  }

  static func hasDrawableOutlines(_ font: CTFont) -> Bool {
    guard let tagArray = CTFontCopyAvailableTables(font, CTFontTableOptions(rawValue: 0)) else { return false }
    let drawable: Set<UInt32> = [0x676C_7966, 0x4346_4620, 0x4346_4632] // 'glyf', 'CFF ', 'CFF2'
    for index in 0..<CFArrayGetCount(tagArray) {
      let tag = UInt32(UInt(bitPattern: CFArrayGetValueAtIndex(tagArray, index)))
      if drawable.contains(tag) { return true }
    }
    return false
  }

  static func fileURL(_ font: CTFont) -> URL? {
    guard let url = CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL,
          FileManager.default.isReadableFile(atPath: url.path) else { return nil }
    return url
  }

  /// Rebuilds a standalone OpenType file from the face's tables.
  private static func sfntData(_ font: CTFont) -> Data? {
    guard let tagArray = CTFontCopyAvailableTables(font, CTFontTableOptions(rawValue: 0)) else { return nil }
    var tables: [(tag: UInt32, data: Data)] = []
    for index in 0..<CFArrayGetCount(tagArray) {
      let tag = UInt32(UInt(bitPattern: CFArrayGetValueAtIndex(tagArray, index)))
      guard let table = CTFontCopyTable(font, CTFontTableTag(tag), CTFontTableOptions(rawValue: 0)) else { continue }
      tables.append((tag, table as Data))
    }
    guard !tables.isEmpty else { return nil }
    return assemble(tables)
  }

  /// A standalone sfnt file from its tables (sorted by tag here).
  static func assemble(_ unsorted: [(tag: UInt32, data: Data)]) -> Data {
    let tables = unsorted.sorted { $0.tag < $1.tag }
    let isCFF = tables.contains { $0.tag == 0x4346_4620 || $0.tag == 0x4346_4632 } // 'CFF ', 'CFF2'
    let count = tables.count
    var entrySelector = 0
    while (1 << (entrySelector + 1)) <= count { entrySelector += 1 }
    let searchRange = (1 << entrySelector) * 16

    var out = Data()
    func u16(_ v: Int) { out.append(contentsOf: [UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]) }
    func u32(_ v: UInt32) { out.append(contentsOf: [UInt8(v >> 24), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]) }
    u32(isCFF ? 0x4F54_544F : 0x0001_0000) // 'OTTO' or TrueType
    u16(count)
    u16(searchRange)
    u16(entrySelector)
    u16(count * 16 - searchRange)
    var offset = 12 + count * 16
    for table in tables {
      u32(table.tag)
      u32(checksum(table.data))
      u32(UInt32(offset))
      u32(UInt32(table.data.count))
      offset += (table.data.count + 3) & ~3
    }
    for table in tables {
      out.append(table.data)
      let pad = (4 - table.data.count % 4) % 4
      if pad > 0 { out.append(Data(count: pad)) }
    }
    return out
  }

  static func checksum(_ data: Data) -> UInt32 {
    var sum: UInt32 = 0
    data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
      let bytes = raw.bindMemory(to: UInt8.self)
      var i = 0
      while i < bytes.count {
        var word: UInt32 = 0
        for k in 0..<4 {
          word <<= 8
          if i + k < bytes.count { word |= UInt32(bytes[i + k]) }
        }
        sum = sum &+ word
        i += 4
      }
    }
    return sum
  }
}

/// Rebuilds a CoreText face as a plain TrueType font from the glyph outlines
/// CoreText draws. Since iOS 18 the only Chinese system font, PingFang, stores
/// its outlines in Apple's private 'hvgl' table, which PDFium (FreeType) cannot
/// read, so PDF text in non-embedded Chinese fonts would stay blank.
/// The file covers Latin, common symbols, CJK punctuation, kana and the CJK
/// ideograph blocks, and is cached per OS version.
enum OutlineFontBuilder {
  private static let version = 1
  private static let lock = NSLock()
  private static let ranges: [ClosedRange<UInt32>] = [
    0x0020...0x007E, 0x00A0...0x00FF, 0x2000...0x206F, 0x2100...0x214F, 0x2190...0x21FF,
    0x2200...0x22FF, 0x2460...0x24FF, 0x2500...0x257F, 0x25A0...0x25FF, 0x2600...0x26FF,
    0x3000...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFE30...0xFE4F,
    0xFF00...0xFFEF,
  ]

  static func cachedFile(for font: CTFont, name: String) -> URL? {
    lock.lock()
    defer { lock.unlock() }
    let manager = FileManager.default
    guard let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
    let dir = caches.appendingPathComponent("system-cjk-fonts", isDirectory: true)
    let os = ProcessInfo.processInfo.operatingSystemVersion
    let url = dir.appendingPathComponent(
      "\(name)-\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)-v\(version).ttf")
    if let size = (try? manager.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 0 {
      return url
    }
    guard let data = build(font, name: name) else { return nil }
    do {
      try manager.createDirectory(at: dir, withIntermediateDirectories: true)
      try data.write(to: url, options: .atomic)
    } catch {
      return nil
    }
    // Files from earlier OS versions or builder versions are not used again.
    for old in (try? manager.contentsOfDirectory(atPath: dir.path)) ?? []
    where old.hasPrefix("\(name)-") && old != url.lastPathComponent {
      try? manager.removeItem(at: dir.appendingPathComponent(old))
    }
    return url
  }

  private struct Point {
    var x: Int
    var y: Int
    var on: Bool
  }

  /// Encoded glyphs of one chunk and their metrics; `ends` are the glyf
  /// offsets after each glyph, relative to the chunk.
  private struct GlyphChunk {
    var glyf = Data()
    var ends: [Int] = []
    var hmtx = Data()
    var xMin = Int.max, yMin = Int.max, xMax = Int.min, yMax = Int.min
    var maxPoints = 0, maxContours = 0, advanceMax = 0, advanceSum = 0
  }

  static func build(_ source: CTFont, name: String) -> Data? {
    let upem = Int(CTFontGetUnitsPerEm(source))
    guard upem >= 16, upem <= 16_384 else { return nil }
    // At a size of one em, CoreText's coordinates are font units.
    let font = CTFontCreateCopyWithAttributes(source, CGFloat(upem), nil, nil)

    // Our glyph id is the code point's index + 1 (0 is .notdef), so runs of
    // code points map to runs of glyph ids and the cmap stays small.
    var codes: [UInt32] = []
    var sourceGlyphs: [CGGlyph] = []
    for range in ranges {
      // All ranges are in the BMP, so one UTF-16 unit per code point.
      var units = range.map { UniChar($0) }
      var glyphs = [CGGlyph](repeating: 0, count: units.count)
      _ = CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count)
      for (index, glyph) in glyphs.enumerated() where glyph != 0 {
        codes.append(range.lowerBound + UInt32(index))
        sourceGlyphs.append(glyph)
      }
    }
    guard !codes.isEmpty, codes.count < 65_000 else { return nil }
    var advances = [CGSize](repeating: .zero, count: sourceGlyphs.count)
    CTFontGetAdvancesForGlyphs(font, .horizontal, sourceGlyphs, &advances, sourceGlyphs.count)

    let numGlyphs = codes.count + 1
    // Outlines are taken in chunks on all but two cores (CTFont is immutable
    // and thread-safe), leaving room for the UI and raster threads; each chunk
    // encodes its glyphs, then the chunks are joined.
    let chunkSize = 256
    let chunkCount = (sourceGlyphs.count + chunkSize - 1) / chunkSize
    var chunks = [GlyphChunk](repeating: GlyphChunk(), count: chunkCount)
    let glyphList = sourceGlyphs, advanceList = advances
    let workers = max(1, min(chunkCount, ProcessInfo.processInfo.activeProcessorCount - 2))
    let nextChunk = NSLock()
    var taken = 0
    func takeChunk() -> Int? {
      nextChunk.lock(); defer { nextChunk.unlock() }
      guard taken < chunkCount else { return nil }
      taken += 1
      return taken - 1
    }
    chunks.withUnsafeMutableBufferPointer { buffer in
      let out = buffer // each chunk index is written by exactly one worker
      // One iteration per worker (not per chunk) bounds the threads in use;
      // concurrentPerform runs at the caller's QoS (.utility, see fontFile).
      DispatchQueue.concurrentPerform(iterations: workers) { _ in
          while let chunkIndex = takeChunk() {
        var chunk = GlyphChunk()
        let first = chunkIndex * chunkSize
        for index in first..<min(first + chunkSize, glyphList.count) {
          // CoreText objects made per glyph are released as we go, not at the end.
          autoreleasepool {
            let contours = outline(font, glyphList[index])
            let advance = min(max(0, Int(advanceList[index].width.rounded())), 0xFFFF)
            chunk.advanceMax = max(chunk.advanceMax, advance)
            chunk.advanceSum += advance
            var lsb = 0
            if !contours.isEmpty {
              var gx0 = Int.max, gy0 = Int.max, gx1 = Int.min, gy1 = Int.min, count = 0
              for contour in contours {
                for p in contour {
                  gx0 = min(gx0, p.x); gy0 = min(gy0, p.y); gx1 = max(gx1, p.x); gy1 = max(gy1, p.y)
                }
                count += contour.count
              }
              chunk.xMin = min(chunk.xMin, gx0); chunk.yMin = min(chunk.yMin, gy0)
              chunk.xMax = max(chunk.xMax, gx1); chunk.yMax = max(chunk.yMax, gy1)
              chunk.maxPoints = max(chunk.maxPoints, count)
              chunk.maxContours = max(chunk.maxContours, contours.count)
              lsb = gx0
              encode(contours, bounds: (gx0, gy0, gx1, gy1), into: &chunk.glyf)
            }
            chunk.ends.append(chunk.glyf.count)
            chunk.hmtx.appendU16(advance)
            chunk.hmtx.appendI16(lsb)
          }
        }
        out[chunkIndex] = chunk
          }
      }
    }

    var glyf = Data()
    glyf.reserveCapacity(chunks.reduce(0) { $0 + $1.glyf.count })
    var loca: [UInt32] = [0, 0] // .notdef is empty
    loca.reserveCapacity(sourceGlyphs.count + 2)
    var hmtx = Data()
    hmtx.reserveCapacity((sourceGlyphs.count + 1) * 4)
    hmtx.appendU16(upem / 2)
    hmtx.appendI16(0)
    var xMin = Int.max, yMin = Int.max, xMax = Int.min, yMax = Int.min
    var maxPoints = 0, maxContours = 0, advanceMax = upem / 2, advanceSum = 0
    for chunk in chunks {
      let base = glyf.count
      glyf.append(chunk.glyf)
      for end in chunk.ends { loca.append(UInt32(base + end)) }
      hmtx.append(chunk.hmtx)
      xMin = min(xMin, chunk.xMin); yMin = min(yMin, chunk.yMin)
      xMax = max(xMax, chunk.xMax); yMax = max(yMax, chunk.yMax)
      maxPoints = max(maxPoints, chunk.maxPoints); maxContours = max(maxContours, chunk.maxContours)
      advanceMax = max(advanceMax, chunk.advanceMax); advanceSum += chunk.advanceSum
    }
    // No outlines at all (a bitmap-only face): nothing PDFium could draw.
    guard !glyf.isEmpty else { return nil }
    let ascent = Int(CTFontGetAscent(font).rounded())
    let descent = Int(CTFontGetDescent(font).rounded())

    var head = Data()
    head.appendU32(0x0001_0000)
    head.appendU32(0x0001_0000)
    head.appendU32(0) // checkSumAdjustment, set below
    head.appendU32(0x5F0F_3CF5)
    head.appendU16(0x000B)
    head.appendU16(upem)
    head.append(Data(count: 16)) // created, modified
    head.appendI16(xMin); head.appendI16(yMin); head.appendI16(xMax); head.appendI16(yMax)
    head.appendU16(0) // macStyle
    head.appendU16(8) // lowestRecPPEM
    head.appendI16(2) // fontDirectionHint
    head.appendI16(1) // long loca
    head.appendI16(0)

    var hhea = Data()
    hhea.appendU32(0x0001_0000)
    hhea.appendI16(ascent); hhea.appendI16(-descent); hhea.appendI16(0)
    hhea.appendU16(advanceMax)
    hhea.appendI16(xMin); hhea.appendI16(0); hhea.appendI16(xMax)
    hhea.appendI16(1); hhea.appendI16(0); hhea.appendI16(0)
    hhea.append(Data(count: 8))
    hhea.appendI16(0)
    hhea.appendU16(numGlyphs)

    var maxp = Data()
    maxp.appendU32(0x0001_0000)
    maxp.appendU16(numGlyphs)
    maxp.appendU16(maxPoints)
    maxp.appendU16(maxContours)
    maxp.appendU16(0); maxp.appendU16(0)
    maxp.appendU16(2) // maxZones
    maxp.append(Data(count: 16))

    var locaData = Data()
    for offset in loca { locaData.appendU32(offset) }

    var post = Data()
    post.appendU32(0x0003_0000)
    post.appendU32(0)
    post.appendI16(-upem / 10); post.appendI16(upem / 20)
    post.append(Data(count: 20))

    var os2 = Data()
    os2.appendU16(4)
    os2.appendI16(advanceSum / max(1, codes.count))
    os2.appendU16(400); os2.appendU16(5); os2.appendU16(0)
    os2.append(Data(count: 20)) // sub/superscript and strikeout
    os2.appendI16(0)
    os2.append(Data(count: 10)) // panose
    os2.appendU32(0x0000_0003) // Basic Latin, Latin-1
    os2.appendU32((1 << 16) | (1 << 17) | (1 << 18) | (1 << 27)) // CJK symbols, kana, ideographs
    os2.appendU32(0); os2.appendU32(0)
    os2.append(contentsOf: Array("NONE".utf8))
    os2.appendU16(0x0040) // regular
    os2.appendU16(Int(min(codes.first!, 0xFFFF))); os2.appendU16(Int(min(codes.last!, 0xFFFF)))
    os2.appendI16(ascent); os2.appendI16(-descent); os2.appendI16(0)
    os2.appendU16(max(0, yMax)); os2.appendU16(max(0, -yMin))
    os2.appendU32((1 << 0) | (1 << 17) | (1 << 18) | (1 << 20)) // Latin 1, JIS, GB2312, Big5
    os2.appendU32(0)
    os2.appendI16(0); os2.appendI16(0); os2.appendU16(0); os2.appendU16(32); os2.appendU16(0)

    let tables: [(tag: UInt32, data: Data)] = [
      (0x6865_6164, head), // head
      (0x6868_6561, hhea), // hhea
      (0x6D61_7870, maxp), // maxp
      (0x686D_7478, hmtx), // hmtx
      (0x6C6F_6361, locaData), // loca
      (0x676C_7966, glyf), // glyf
      (0x636D_6170, cmap(codes)), // cmap
      (0x706F_7374, post), // post
      (0x4F53_2F32, os2), // OS/2
      (0x6E61_6D65, nameTable(name)), // name
    ]
    var out = SystemFonts.assemble(tables)
    // checkSumAdjustment: head is found through the table directory.
    let count = Int(out[4]) << 8 | Int(out[5])
    for entry in 0..<count {
      let base = 12 + entry * 16
      let tag = out.readU32(base)
      if tag == 0x6865_6164 {
        let offset = Int(out.readU32(base + 8))
        let adjustment = 0xB1B0_AFBA &- SystemFonts.checksum(out)
        out.writeU32(offset + 8, adjustment)
      }
    }
    return out
  }

  /// The glyph's contours as TrueType points (cubic curves split in two and
  /// approximated by one quadratic each).
  private static func outline(_ font: CTFont, _ glyph: CGGlyph) -> [[Point]] {
    guard let path = CTFontCreatePathForGlyph(font, glyph, nil) else { return [] }
    var contours: [[Point]] = []
    var current: [Point] = []
    var last = CGPoint.zero
    // Within the Int16 range of glyf coordinates and of their deltas.
    func point(_ p: CGPoint, _ on: Bool) -> Point {
      func clamp(_ v: CGFloat) -> Int { Int(min(max(v.rounded(), -16_000), 16_000)) }
      return Point(x: clamp(p.x), y: clamp(p.y), on: on)
    }
    func finish() {
      if current.count > 1, let first = current.first, let end = current.last,
         end.on, end.x == first.x, end.y == first.y {
        current.removeLast()
      }
      if current.count >= 2 { contours.append(current) }
      current = []
    }
    func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
    func quadControl(_ p0: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ p3: CGPoint) -> CGPoint {
      CGPoint(x: (3 * (c1.x + c2.x) - p0.x - p3.x) / 4, y: (3 * (c1.y + c2.y) - p0.y - p3.y) / 4)
    }
    path.applyWithBlock { element in
      let pts = element.pointee.points
      switch element.pointee.type {
      case .moveToPoint:
        finish()
        current.append(point(pts[0], true))
        last = pts[0]
      case .addLineToPoint:
        current.append(point(pts[0], true))
        last = pts[0]
      case .addQuadCurveToPoint:
        current.append(point(pts[0], false))
        current.append(point(pts[1], true))
        last = pts[1]
      case .addCurveToPoint:
        let p0 = last, c1 = pts[0], c2 = pts[1], p3 = pts[2]
        let a = mid(p0, c1), b = mid(c1, c2), c = mid(c2, p3)
        let d = mid(a, b), e = mid(b, c), m = mid(d, e)
        current.append(point(quadControl(p0, a, d, m), false))
        current.append(point(m, true))
        current.append(point(quadControl(m, e, c, p3), false))
        current.append(point(p3, true))
        last = p3
      case .closeSubpath:
        finish()
      @unknown default:
        break
      }
    }
    finish()
    return contours
  }

  private static func encode(_ contours: [[Point]], bounds: (Int, Int, Int, Int), into data: inout Data) {
    data.appendI16(contours.count)
    data.appendI16(bounds.0); data.appendI16(bounds.1); data.appendI16(bounds.2); data.appendI16(bounds.3)
    var end = -1
    for contour in contours {
      end += contour.count
      data.appendU16(end)
    }
    data.appendU16(0) // no instructions
    var flags = Data(), xs = Data(), ys = Data()
    var px = 0, py = 0
    for p in contours.joined() {
      var flag: UInt8 = p.on ? 0x01 : 0
      let dx = p.x - px, dy = p.y - py
      if dx == 0 {
        flag |= 0x10
      } else if abs(dx) < 256 {
        flag |= 0x02 | (dx > 0 ? 0x10 : 0)
        xs.append(UInt8(abs(dx)))
      } else {
        xs.appendI16(dx)
      }
      if dy == 0 {
        flag |= 0x20
      } else if abs(dy) < 256 {
        flag |= 0x04 | (dy > 0 ? 0x20 : 0)
        ys.append(UInt8(abs(dy)))
      } else {
        ys.appendI16(dy)
      }
      flags.append(flag)
      px = p.x
      py = p.y
    }
    data.append(flags)
    data.append(xs)
    data.append(ys)
    while data.count % 4 != 0 { data.append(0) }
  }

  /// Format 4 for (3,1) when it fits, and format 12 for (3,10).
  private static func cmap(_ codes: [UInt32]) -> Data {
    var runs: [(start: UInt32, end: UInt32, glyph: Int)] = []
    for (index, code) in codes.enumerated() {
      if let lastRun = runs.last, lastRun.end + 1 == code {
        runs[runs.count - 1].end = code
      } else {
        runs.append((code, code, index + 1))
      }
    }
    var format12 = Data()
    format12.appendU16(12); format12.appendU16(0)
    format12.appendU32(UInt32(16 + runs.count * 12))
    format12.appendU32(0)
    format12.appendU32(UInt32(runs.count))
    for run in runs {
      format12.appendU32(run.start); format12.appendU32(run.end); format12.appendU32(UInt32(run.glyph))
    }
    let segCount = runs.count + 1
    var format4: Data?
    if 16 + segCount * 8 <= 0xFFFF {
      var f = Data()
      f.appendU16(4)
      f.appendU16(16 + segCount * 8)
      f.appendU16(0)
      f.appendU16(segCount * 2)
      var selector = 0
      while (1 << (selector + 1)) <= segCount { selector += 1 }
      f.appendU16((1 << selector) * 2); f.appendU16(selector); f.appendU16(segCount * 2 - (1 << selector) * 2)
      for run in runs { f.appendU16(Int(run.end)) }
      f.appendU16(0xFFFF)
      f.appendU16(0)
      for run in runs { f.appendU16(Int(run.start)) }
      f.appendU16(0xFFFF)
      for run in runs { f.appendU16((run.glyph - Int(run.start)) & 0xFFFF) }
      f.appendU16(1)
      for _ in 0...runs.count { f.appendU16(0) }
      format4 = f
    }
    // (3,1) takes format 4 only; without one, just (3,10) with format 12.
    var out = Data()
    out.appendU16(0)
    out.appendU16(format4 == nil ? 1 : 2)
    let headerSize = 4 + (format4 == nil ? 1 : 2) * 8
    let offset12 = headerSize + (format4?.count ?? 0)
    if format4 != nil { out.appendU16(3); out.appendU16(1); out.appendU32(UInt32(headerSize)) }
    out.appendU16(3); out.appendU16(10); out.appendU32(UInt32(offset12))
    if let format4 { out.append(format4) }
    out.append(format12)
    return out
  }

  private static func nameTable(_ name: String) -> Data {
    let records: [(id: Int, value: String)] = [(1, name), (2, "Regular"), (4, name), (6, name)]
    var strings = Data()
    var out = Data()
    out.appendU16(0)
    out.appendU16(records.count)
    out.appendU16(6 + records.count * 12)
    for record in records {
      let bytes = Data(record.value.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
      out.appendU16(3); out.appendU16(1); out.appendU16(0x0409); out.appendU16(record.id)
      out.appendU16(bytes.count); out.appendU16(strings.count)
      strings.append(bytes)
    }
    out.append(strings)
    return out
  }
}

private extension Data {
  mutating func appendU16(_ v: Int) { append(contentsOf: [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]) }
  mutating func appendI16(_ v: Int) { appendU16(v & 0xFFFF) }
  mutating func appendU32(_ v: UInt32) {
    append(contentsOf: [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
  }
  func readU32(_ at: Int) -> UInt32 {
    let i = startIndex + at
    return UInt32(self[i]) << 24 | UInt32(self[i + 1]) << 16 | UInt32(self[i + 2]) << 8 | UInt32(self[i + 3])
  }
  mutating func writeU32(_ at: Int, _ v: UInt32) {
    let i = startIndex + at
    self[i] = UInt8(v >> 24); self[i + 1] = UInt8((v >> 16) & 0xFF)
    self[i + 2] = UInt8((v >> 8) & 0xFF); self[i + 3] = UInt8(v & 0xFF)
  }
}