class Bookmark {
  const Bookmark({
    required this.id,
    required this.docKey,
    required this.page,
    required this.name,
    required this.createdMs,
    this.displayName,
  });

  final int id;
  final String docKey;

  /// One-based PDF page number.
  final int page;
  final String name;
  final int createdMs;
  final String? displayName;
}

abstract interface class BookmarkRepository {
  Future<int> add({
    required String docKey,
    required int page,
    required String name,
    required int createdMs,
  });

  Future<void> rename({required int id, required String name});
  Future<void> delete({required int id});

  /// Lists newest first. A null key includes all documents.
  Future<List<Bookmark>> list({String? docKey});
}

const bookmarkNameMaxLength = 256;

String? bookmarkNameError(String? value) {
  final name = value?.trim() ?? '';
  if (name.isEmpty) return '名前を入力してください。';
  if (name.runes.take(bookmarkNameMaxLength + 1).length >
      bookmarkNameMaxLength) {
    return '名前は$bookmarkNameMaxLength文字以内で入力してください。';
  }
  return null;
}

void validateBookmarkPage(int page) {
  RangeError.checkValueInInterval(page, 1, 0xffffffff, 'page');
}

void validateBookmarkDocKey(String docKey) {
  if (docKey.trim().isEmpty) {
    throw ArgumentError('しおりの文書キーを入力してください。');
  }
}

void validateBookmarkName(String name) {
  final error = bookmarkNameError(name);
  if (error != null) throw ArgumentError(error);
}
