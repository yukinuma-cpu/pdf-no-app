import 'bookmark_repository.dart';

class InMemoryBookmarkRepository implements BookmarkRepository {
  final _bookmarks = <int, Bookmark>{};
  int _nextId = 1;

  @override
  Future<int> add({
    required String docKey,
    required int page,
    required String name,
    required int createdMs,
  }) async {
    validateBookmarkPage(page);
    final error = bookmarkNameError(name);
    if (error != null) throw ArgumentError(error);
    final id = _nextId++;
    _bookmarks[id] = Bookmark(
      id: id,
      docKey: docKey,
      page: page,
      name: name.trim(),
      createdMs: createdMs,
    );
    return id;
  }

  @override
  Future<void> rename({required int id, required String name}) async {
    final error = bookmarkNameError(name);
    if (error != null) throw ArgumentError(error);
    final bookmark = _bookmarks[id];
    if (bookmark == null) return;
    _bookmarks[id] = Bookmark(
      id: id,
      docKey: bookmark.docKey,
      page: bookmark.page,
      name: name.trim(),
      createdMs: bookmark.createdMs,
      displayName: bookmark.displayName,
    );
  }

  @override
  Future<void> delete({required int id}) async {
    _bookmarks.remove(id);
  }

  @override
  Future<List<Bookmark>> list({String? docKey}) async {
    return _bookmarks.values
        .where((bookmark) => docKey == null || bookmark.docKey == docKey)
        .toList()
      ..sort((a, b) {
        final newestFirst = b.createdMs.compareTo(a.createdMs);
        return newestFirst == 0 ? b.id.compareTo(a.id) : newestFirst;
      });
  }
}
