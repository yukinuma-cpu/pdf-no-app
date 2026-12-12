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
    validateBookmarkDocKey(docKey);
    validateBookmarkName(name);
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
    validateBookmarkName(name);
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

  void deleteByDocument(String docKey) {
    _bookmarks.removeWhere((_, bookmark) => bookmark.docKey == docKey);
  }

  void relocateDocument(String oldKey, String newKey) {
    _bookmarks.updateAll(
      (_, bookmark) => bookmark.docKey != oldKey
          ? bookmark
          : Bookmark(
              id: bookmark.id,
              docKey: newKey,
              page: bookmark.page,
              name: bookmark.name,
              createdMs: bookmark.createdMs,
              displayName: bookmark.displayName,
            ),
    );
  }

  void clearAll() => _bookmarks.clear();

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
