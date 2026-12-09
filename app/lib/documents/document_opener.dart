import '../platform/file_access.dart';

class _SharedRead {
  _SharedRead(this.opened);

  final Future<OpenedDocument> opened;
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

  Future<void> release(String documentKey) async {
    final read = _reads[documentKey];
    if (read == null || --read.references != 0) return;
    _reads.remove(documentKey);
    await fileAccess.close((await read.opened).handleId);
  }
}
