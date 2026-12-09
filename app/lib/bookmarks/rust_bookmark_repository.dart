import '../src/rust/api/history_api.dart' as ffi;
import 'bookmark_repository.dart';

/// Uses the history database opened by RustHistoryRepository.
class RustBookmarkRepository implements BookmarkRepository {
  const RustBookmarkRepository();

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
    return ffi.bookmarkAdd(
      docKey: docKey,
      page: page,
      name: name,
      createdMs: createdMs,
    );
  }

  @override
  Future<void> rename({required int id, required String name}) async {
    validateBookmarkName(name);
    await ffi.bookmarkRename(id: id, name: name);
  }

  @override
  Future<void> delete({required int id}) => ffi.bookmarkDelete(id: id);

  @override
  Future<List<Bookmark>> list({String? docKey}) async =>
      (await ffi.bookmarkList(docKey: docKey))
          .map(
            (row) => Bookmark(
              id: row.id,
              docKey: row.docKey,
              page: row.page,
              name: row.name,
              createdMs: row.createdMs,
              displayName: row.displayName,
            ),
          )
          .toList();
}
