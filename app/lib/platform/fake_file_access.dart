import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'file_access.dart';

/// In-memory files keyed by simulated paths. Seed [files] and [nextSelection]
/// before a pick. A null selection simulates cancelling the picker.
class FakeFileAccess implements FileAccessApi {
  final files = <String, Uint8List>{};
  final openHandles = <String, String>{};
  final _persisted = <String, String>{};

  List<PickedDocument>? nextSelection;
  final selectionPaths = <String, String>{};
  final pendingWriteBackReviews = <String>{};
  int _nextHandle = 0;

  @override
  Future<List<PickedDocument>> pickPdfs({bool multiple = true}) async {
    final selection = nextSelection;
    nextSelection = null;
    if (selection == null) throw PlatformException(code: 'cancelled');
    final picked = multiple ? selection : selection.take(1).toList();
    for (final document in picked) {
      _persisted[document.documentKey] =
          selectionPaths[document.documentKey] ?? document.documentKey;
    }
    return List.of(picked);
  }

  String _path(String documentKey) {
    final uri = Uri.tryParse(documentKey);
    if (uri?.scheme == 'file') return uri!.toFilePath();
    final path = _persisted[documentKey];
    if (path == null) throw PlatformException(code: 'permission_lost');
    return path;
  }

  String _existingPath(String documentKey) {
    final path = _path(documentKey);
    if (!files.containsKey(path)) throw PlatformException(code: 'not_found');
    return path;
  }

  @override
  Future<OpenedDocument> openForRead(String documentKey) async {
    final path = _existingPath(documentKey);
    final handleId = '${_nextHandle++}';
    openHandles[handleId] = path;
    return OpenedDocument(path: path, handleId: handleId);
  }

  @override
  Future<void> close(String handleId) async => openHandles.remove(handleId);

  @override
  Future<bool> isAccessible(String documentKey) async {
    try {
      _existingPath(documentKey);
      return true;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> canWrite(String documentKey) => isAccessible(documentKey);

  @override
  Future<void> exportPdf(String sourcePath) async {}

  @override
  Future<bool> copyWriteBackBackup(
    String documentKey,
    String directory,
  ) async => false;

  @override
  Future<void> writeBack(
    String documentKey,
    String sourcePath, {
    String? expectedOriginal,
  }) async {
    _requireResolved(documentKey);
    final path = _existingPath(documentKey);
    if (expectedOriginal != null &&
        !listEquals(files[path], files[expectedOriginal])) {
      throw PlatformException(code: 'original_changed');
    }
    final source = files[sourcePath];
    if (source == null) throw PlatformException(code: 'not_found');
    files[path] = Uint8List.fromList(source);
  }

  @override
  Future<WriteBackRecoveryResult> recoverWriteBack(String documentKey) async =>
      pendingWriteBackReviews.contains(documentKey)
      ? WriteBackRecoveryResult.needsReview
      : WriteBackRecoveryResult.resolved;

  void _requireResolved(String documentKey) {
    if (pendingWriteBackReviews.contains(documentKey)) {
      throw PlatformException(code: 'needs_review');
    }
  }

  @override
  Future<List<String>> persistedDocumentKeys() async =>
      _persisted.keys.toList();

  @override
  Future<void> forget(String documentKey) async {
    if (Uri.tryParse(documentKey)?.scheme == 'file') return;
    _requireResolved(documentKey);
    _persisted.remove(documentKey);
  }
}
