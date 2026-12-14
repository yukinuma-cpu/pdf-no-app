import 'package:flutter/services.dart';

class PickedDocument {
  const PickedDocument({
    required this.documentKey,
    required this.displayName,
    this.size,
    this.readOnly = false,
  });

  final String documentKey;
  final String displayName;
  final int? size;
  final bool readOnly;
}

class OpenedDocument {
  const OpenedDocument({required this.path, required this.handleId});

  final String path;
  final String handleId;
}

enum WriteBackRecoveryResult {
  /// The document needs no further recovery.
  resolved,

  /// The current content and saved backup require manual review.
  needsReview,
}

abstract class FileAccessApi {
  Future<List<PickedDocument>> pickPdfs({bool multiple = true});

  /// Keep the handle open until all native readers have finished with the path.
  Future<OpenedDocument> openForRead(String documentKey);

  Future<void> close(String handleId);
  Future<bool> isAccessible(String documentKey);

  /// The caller must finish and verify the app-local source before saving.
  Future<void> writeBack(
    String documentKey,
    String sourcePath, {
    String? expectedOriginal,
  });
  Future<bool> canWrite(String documentKey);
  Future<void> exportPdf(String sourcePath);

  /// Check and, when safe, resolve an interrupted write-back.
  Future<WriteBackRecoveryResult> recoverWriteBack(String documentKey);

  /// Write a verified original-backup.pdf into a caller-owned temp directory.
  Future<bool> copyWriteBackBackup(String documentKey, String directory);
  Future<List<String>> persistedDocumentKeys();
  Future<void> forget(String documentKey);
}

/// Native errors are propagated as [PlatformException] with the channel code.
class FileAccess implements FileAccessApi, ImagePickerApi, DocumentScannerApi {
  const FileAccess();

  @override
  Future<List<PickedImage>> pickImages() => _readPickedImages('pickImages');

  @override
  Future<List<PickedImage>> scanImages() => _readPickedImages('scanImages');

  @override
  Future<void> openCameraSettings() =>
      _channel.invokeMethod<void>('openCameraSettings');

  Future<List<PickedImage>> _readPickedImages(String method) async {
    final images = await _channel.invokeListMethod<Map<Object?, Object?>>(
      method,
    );
    return [
      for (final image in images ?? const [])
        PickedImage(
          image['displayName'] as String,
          image['bytes'] as Uint8List,
        ),
    ];
  }

  static const _channel = MethodChannel('pdfnoapp/file_access');

  /// Set the iOS backup exclusion flag on an app-local file.
  Future<void> excludeFromBackup(String path) =>
      _channel.invokeMethod<void>('excludeFromBackup', {'path': path});

  @override
  Future<List<PickedDocument>> pickPdfs({bool multiple = true}) async {
    final documents = await _channel.invokeListMethod<Map<Object?, Object?>>(
      'pickPdfs',
      {'multiple': multiple},
    );
    return documents!.map((document) {
      return PickedDocument(
        documentKey: document['documentKey'] as String,
        displayName: document['displayName'] as String,
        size: document['size'] as int?,
      );
    }).toList();
  }

  @override
  Future<OpenedDocument> openForRead(String documentKey) async {
    final opened = (await _channel.invokeMapMethod<String, String>(
      'openForRead',
      {'documentKey': documentKey},
    ))!;
    return OpenedDocument(path: opened['path']!, handleId: opened['handleId']!);
  }

  @override
  Future<void> close(String handleId) =>
      _channel.invokeMethod<void>('close', {'handleId': handleId});

  @override
  Future<bool> isAccessible(String documentKey) async => (await _channel
      .invokeMethod<bool>('isAccessible', {'documentKey': documentKey}))!;

  @override
  Future<bool> canWrite(String documentKey) async =>
      await _channel.invokeMethod<bool>('canWrite', {
        'documentKey': documentKey,
      }) ??
      false;

  @override
  Future<void> exportPdf(String sourcePath) =>
      _channel.invokeMethod<void>('exportPdf', {'sourcePath': sourcePath});

  @override
  Future<bool> copyWriteBackBackup(
    String documentKey,
    String directory,
  ) async =>
      await _channel.invokeMethod<bool>('copyWriteBackBackup', {
        'documentKey': documentKey,
        'directory': directory,
      }) ??
      false;

  @override
  Future<void> writeBack(
    String documentKey,
    String sourcePath, {
    String? expectedOriginal,
  }) => _channel.invokeMethod<void>('writeBack', {
    'documentKey': documentKey,
    'sourcePath': sourcePath,
    'expectedOriginal': ?expectedOriginal,
  });

  @override
  Future<WriteBackRecoveryResult> recoverWriteBack(String documentKey) async {
    final result = await _channel.invokeMethod<String>('recoverWriteBack', {
      'documentKey': documentKey,
    });
    return switch (result) {
      null => WriteBackRecoveryResult.resolved,
      'needs_review' => WriteBackRecoveryResult.needsReview,
      _ => throw StateError('Unknown write-back recovery result: $result'),
    };
  }

  @override
  Future<List<String>> persistedDocumentKeys() async =>
      (await _channel.invokeListMethod<String>('persistedDocumentKeys'))!;

  @override
  Future<void> forget(String documentKey) =>
      _channel.invokeMethod<void>('forget', {'documentKey': documentKey});
}

class PickedImage {
  const PickedImage(this.displayName, this.bytes);

  final String displayName;
  final Uint8List bytes;
}

abstract interface class ImagePickerApi {
  Future<List<PickedImage>> pickImages();
}

abstract interface class DocumentScannerApi {
  Future<List<PickedImage>> scanImages();
  Future<void> openCameraSettings();
}
