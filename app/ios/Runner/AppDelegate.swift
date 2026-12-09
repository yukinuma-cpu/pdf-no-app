import Darwin
import Flutter
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var fileAccess: FileAccessChannel?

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
      fileAccess = FileAccessChannel(messenger: registrar.messenger())
    }
  }
}

private final class FileAccessChannel: NSObject, UIDocumentPickerDelegate,
  UIAdaptivePresentationControllerDelegate
{
  private struct AccessError: Error {
    let code: String
    let message: String

    init(_ code: String, _ message: String) {
      self.code = code
      self.message = message
    }
  }

  private struct Access {
    let url: URL
    let scoped: Bool

    func close() {
      if scoped { url.stopAccessingSecurityScopedResource() }
    }
  }

  private static let io = DispatchQueue(label: "pdfnoapp.file_access")
  private let channel: FlutterMethodChannel
  private let defaults = UserDefaults.standard
  private let files = FileManager.default
  private let prefix = "ios-bookmark:"
  private var handles: [String: Access] = [:]
  private var pickerResult: FlutterResult?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "pdfnoapp/file_access", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "io_error", message: "File access unavailable", details: nil))
        return
      }
      self.handle(call, result: result)
    }
  }

  deinit {
    handles.values.forEach { $0.close() }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "pickPdfs":
      pick(multiple: arguments["multiple"] as? Bool ?? true, result: result)
    case "close":
      runIO(result) {
        self.handles.removeValue(forKey: try self.string("handleId", in: arguments))?.close()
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
    case "openForRead", "isAccessible", "writeBack", "recoverWriteBack", "forget":
      runIO(result) {
        let key = try self.string("documentKey", in: arguments)
        switch call.method {
        case "openForRead":
          return try self.open(key)
        case "isAccessible":
          guard let access = try? self.checkedRead(key) else { return false }
          access.close()
          return true
        case "writeBack":
          let path = try self.string("sourcePath", in: arguments)
          try self.writeBack(key, sourcePath: path)
        case "forget":
          if !key.hasPrefix("file:") {
            self.defaults.removeObject(forKey: try self.storageKey(key))
          }
        default:
          // Coordinated replacement has no SAF backup to recover.
          break
        }
        return nil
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

  private func runIO(_ result: @escaping FlutterResult, _ operation: @escaping () throws -> Any?) {
    Self.io.async {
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

  private func pick(multiple: Bool, result: @escaping FlutterResult) {
    guard pickerResult == nil,
      let window = UIApplication.shared.connectedScenes
        .compactMap({ $0 as? UIWindowScene })
        .filter({ $0.activationState == .foregroundActive })
        .compactMap({ $0.windows.first(where: { $0.isKeyWindow }) }).first,
      var presenter = window.rootViewController
    else {
      result(FlutterError(code: "io_error", message: "PDF picker unavailable", details: nil))
      return
    }
    while let presented = presenter.presentedViewController { presenter = presented }
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: false)
    picker.allowsMultipleSelection = multiple
    picker.delegate = self
    picker.presentationController?.delegate = self
    pickerResult = result
    presenter.present(picker, animated: true)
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
    result?(FlutterError(code: "cancelled", message: "No PDF selected", details: nil))
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let result = pickerResult else { return }
    pickerResult = nil
    runIO(result) {
      guard !urls.isEmpty else { throw AccessError("cancelled", "No PDF selected") }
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

  private func appFile(_ url: URL) throws -> URL {
    let canonical = url.resolvingSymlinksInPath().standardizedFileURL
    let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().standardizedFileURL
    guard url.isFileURL, (url.host ?? "").isEmpty, canonical.path.hasPrefix(home.path + "/") else {
      throw AccessError("permission_lost", "Path must be in the app container")
    }
    return canonical
  }

  private func acquire(_ key: String) throws -> Access {
    if key.hasPrefix("file:"), let url = URL(string: key) {
      return Access(url: try appFile(url), scoped: false)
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
        var coordinationError: NSError?
        var readError: Error?
        NSFileCoordinator().coordinate(readingItemAt: access.url, options: [],
                                       error: &coordinationError) { url in
          do { try self.checkFile(url) } catch { readError = error }
        }
        if let error = readError ?? coordinationError { throw error }
      } else {
        try checkFile(access.url)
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

  private func open(_ key: String) throws -> [String: String] {
    let access = try checkedRead(key)
    let handle = UUID().uuidString
    handles[handle] = access
    return ["path": access.url.path, "handleId": handle]
  }

  private func writeBack(_ key: String, sourcePath: String) throws {
    guard sourcePath.hasPrefix("/") else { throw AccessError("io_error", "Expected an absolute path") }
    let source = try appFile(URL(fileURLWithPath: sourcePath))
    try checkFile(source)
    let access = try acquire(key)
    defer { access.close() }
    if !access.scoped {
      try checkFile(access.url)
      try replace(access.url, with: source, coordinated: false)
      return
    }
    var coordinationError: NSError?
    var replaceError: Error?
    NSFileCoordinator().coordinate(writingItemAt: access.url, options: .forReplacing,
                                   error: &coordinationError) { url in
      do {
        try self.checkFile(url)
        try self.replace(url, with: source, coordinated: true)
      } catch {
        replaceError = error
      }
    }
    if let error = replaceError ?? coordinationError { throw error }
  }

  private func replace(_ original: URL, with source: URL, coordinated: Bool) throws {
    let directory = original.deletingLastPathComponent()
    let name = ".writeback-" + UUID().uuidString + ".tmp"
    var temporary = directory.appendingPathComponent(name)
    var replacementDirectory: URL?
    defer {
      if let replacementDirectory = replacementDirectory {
        try? files.removeItem(at: replacementDirectory)
      } else {
        try? files.removeItem(at: temporary)
      }
    }
    do {
      try files.copyItem(at: source, to: temporary)
    } catch {
      guard coordinated else { throw error }
      try? files.removeItem(at: temporary)
      let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                  appropriateFor: original, create: true)
      replacementDirectory = staging
      temporary = staging.appendingPathComponent(name)
      try files.copyItem(at: source, to: temporary)
    }
    let handle = try FileHandle(forWritingTo: temporary)
    defer { try? handle.close() }
    try handle.synchronize()
    if coordinated {
      _ = try files.replaceItemAt(original, withItemAt: temporary)
    } else if rename(temporary.path, original.path) != 0 {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
  }
}
