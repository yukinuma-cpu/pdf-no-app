import '../platform/file_access.dart';

class _SharedRead {
  _SharedRead(this.opened);

  Future<OpenedDocument> opened;
  int references = 0;
}

/// Each successful acquire must be paired with a release, including for hidden tabs.
class DocumentOpener {
  DocumentOpener(this.fileAccess);

  final FileAccessApi fileAccess;
  final _reads = <String, _SharedRead>{};

  Future<String> acquire(String documentKey) async {
    final read = _reads.putIfAbsent(
      documentKey,
      () => _SharedRead(Future.sync(() => fileAccess.openForRead(documentKey))),
    );
    read.references++;
    try {
      return (await read.opened).path;
    } catch (_) {
      if (--read.references == 0) _reads.remove(documentKey);
      rethrow;
    }
  }

  /// Swap the shared native read after a write-back. Existing PDFium readers
  /// retain the previous handle until their widgets have been removed.
  Future<({Future<String> path, Future<void> Function() closePrevious})>
  refresh(String documentKey) async {
    final read = _reads[documentKey]!;
    final previous = await read.opened;
    final opened = await fileAccess.openForRead(documentKey);
    if (!identical(_reads[documentKey], read)) {
      await fileAccess.close(opened.handleId);
      throw StateError('The document closed during reload.');
    }
    read.opened = Future.value(opened);
    return (
      path: Future.value(opened.path),
      closePrevious: () => fileAccess.close(previous.handleId),
    );
  }

  Future<void> release(String documentKey) async {
    final read = _reads[documentKey];
    if (read == null || --read.references != 0) return;
    _reads.remove(documentKey);
    await fileAccess.close((await read.opened).handleId);
  }
}
