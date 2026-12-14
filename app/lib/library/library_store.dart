import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart' show StringCharacters;

import 'package:path_provider/path_provider.dart';

import '../platform/file_access.dart';

Future<Directory> conversionLibraryRoot() async {
  final documents = await getApplicationDocumentsDirectory();
  return Directory('${documents.path}/ライブラリ').create(recursive: true);
}

typedef LibraryRelocation = Future<void> Function(
  Map<String, PickedDocument> documents,
);
typedef _Move = ({String path, String target, bool folder});

enum LibrarySort { name, modified }

enum LibraryError {
  invalidName,
  nameTooLong,
  rootUnavailable,
  folderUnavailable,
  outsideLibrary,
  entryUnavailable,
  duplicateName,
  movingFolderAndChild,
  movingIntoSelection,
  partialMove,
  cannotDelete,
  deletionContentsChanged,
  partialDelete,
  pdfRequired,
  unsavedEdits,
}

class LibraryException implements Exception {
  const LibraryException(this.code);

  final LibraryError code;
}

class LibraryEntry {
  const LibraryEntry(this.path, this.isFolder, this.modified);

  final String path;
  final bool isFolder;
  final DateTime modified;

  String get name => path.split('/').last;
}

/// Paths are relative to the library root. An empty path means the root.
/// Types and listings must not follow symbolic links.
abstract interface class LibraryFileSystem {
  Future<void> initialize();
  Future<FileSystemEntityType> type(String path);
  Future<List<String>> children(String folder);
  Future<DateTime> modified(String path);
  Future<void> createFolder(String path);
  Future<void> rename(String from, String to, {required bool folder});
  Future<void> delete(String path, {required bool folder});
  Future<void> copyPdf(String sourcePath, String to);
  String localPath(String path);
}

class IoLibraryFileSystem implements LibraryFileSystem {
  IoLibraryFileSystem(this.root);

  final Directory root;

  @override
  String localPath(String path) =>
      path.isEmpty ? root.path : '${root.path}/$path';

  @override
  Future<void> initialize() async {
    if (await type('') == FileSystemEntityType.notFound) {
      await root.create();
    }
  }

  @override
  Future<FileSystemEntityType> type(String path) =>
      FileSystemEntity.type(localPath(path), followLinks: false);

  @override
  Future<List<String>> children(String folder) => Directory(localPath(folder))
      .list(followLinks: false)
      .map(
        (entry) => entry.uri.pathSegments.where((part) => part.isNotEmpty).last,
      )
      .toList();

  @override
  Future<DateTime> modified(String path) async =>
      (await FileStat.stat(localPath(path))).modified;

  @override
  Future<void> createFolder(String path) async {
    await Directory(localPath(path)).create();
  }

  @override
  Future<void> rename(String from, String to, {required bool folder}) async {
    if (folder) {
      await Directory(localPath(from)).rename(localPath(to));
    } else {
      await File(localPath(from)).rename(localPath(to));
    }
  }

  @override
  Future<void> delete(String path, {required bool folder}) async {
    if (folder) {
      await Directory(localPath(path)).delete();
    } else {
      await File(localPath(path)).delete();
    }
  }

  @override
  Future<void> copyPdf(String sourcePath, String to) async {
    final staging = await root.createTemp('.copy-');
    try {
      final copy = File('${staging.path}/copy');
      final output = await copy.open(mode: FileMode.write);
      try {
        await for (final chunk in File(sourcePath).openRead()) {
          await output.writeFrom(chunk);
        }
      } finally {
        await output.close();
      }
      await copy.rename(localPath(to));
    } finally {
      await staging.delete(recursive: true);
    }
  }
}

class LibraryStore {
  LibraryStore(this._fs);

  final LibraryFileSystem _fs;
  Future<void> _pending = Future.value();

  static final _invalid = RegExp(r'[<>:"/\\|?*\x00-\x1f\x7f]');
  static final _pdf = RegExp(r'\.pdf$', caseSensitive: false);

  static void validateName(String name) {
    if (name.isEmpty ||
        name != name.trim() ||
        name.startsWith('.') ||
        name.endsWith('.') ||
        _invalid.hasMatch(name)) {
      throw const LibraryException(LibraryError.invalidName);
    }
    if (utf8.encode(name).length > 255) {
      throw const LibraryException(LibraryError.nameTooLong);
    }
  }

  Future<T> _run<T>(Future<T> Function() action) {
    final result = _pending.then((_) async {
      await _fs.initialize();
      await _folder('');
      return action();
    });
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  static String _join(String parent, String name) =>
      parent.isEmpty ? name : '$parent/$name';

  static String _parent(String path) =>
      path.contains('/') ? path.substring(0, path.lastIndexOf('/')) : '';

  Future<void> _folder(String path) async {
    var current = '';
    if (await _fs.type(current) != FileSystemEntityType.directory) {
      throw const LibraryException(LibraryError.rootUnavailable);
    }
    if (path.isEmpty) return;
    for (final part in path.split('/')) {
      validateName(part);
      current = _join(current, part);
      if (await _fs.type(current) != FileSystemEntityType.directory) {
        throw const LibraryException(LibraryError.folderUnavailable);
      }
    }
  }

  Future<bool> _entryIsFolder(String path) async {
    validateName(path.split('/').last);
    // A leading slash has an empty first component, including '/name'.
    if (path.startsWith('/')) {
      throw const LibraryException(LibraryError.outsideLibrary);
    }
    await _folder(_parent(path));
    final type = await _fs.type(path);
    if (type == FileSystemEntityType.directory) return true;
    if (type == FileSystemEntityType.file && _pdf.hasMatch(path)) return false;
    throw const LibraryException(LibraryError.entryUnavailable);
  }

  Future<List<LibraryEntry>> list(String folder, LibrarySort sort) =>
      _run(() async {
        await _folder(folder);
        final entries = <LibraryEntry>[];
        for (final name in await _fs.children(folder)) {
          try {
            validateName(name);
          } on LibraryException {
            continue;
          }
          final path = _join(folder, name);
          final type = await _fs.type(path);
          final isFolder = type == FileSystemEntityType.directory;
          if (isFolder ||
              (type == FileSystemEntityType.file && _pdf.hasMatch(name))) {
            entries.add(LibraryEntry(path, isFolder, await _fs.modified(path)));
          }
        }
        entries.sort((a, b) {
          if (a.isFolder != b.isFolder) return a.isFolder ? -1 : 1;
          if (sort == LibrarySort.modified) {
            final byDate = b.modified.compareTo(a.modified);
            if (byDate != 0) return byDate;
          }
          final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
          return byName == 0 ? a.name.compareTo(b.name) : byName;
        });
        return entries;
      });

  Future<bool> _exists(String folder, String name, {String? except}) async {
    final foldedName = name.toLowerCase();
    final children = await _fs.children(folder);
    if (children.any(
      (child) =>
          _join(folder, child) != except && child.toLowerCase() == foldedName,
    )) {
      return true;
    }
    // The filesystem may resolve a case-only rename back to the source.
    if (except != null &&
        children.any(
          (child) =>
              _join(folder, child) == except &&
              child.toLowerCase() == foldedName,
        )) {
      return false;
    }
    return await _fs.type(_join(folder, name)) != FileSystemEntityType.notFound;
  }

  Future<String> _destination(
    String folder,
    String name, {
    String? except,
  }) async {
    validateName(name);
    if (await _exists(folder, name, except: except)) {
      throw const LibraryException(LibraryError.duplicateName);
    }
    return _join(folder, name);
  }

  Future<void> createFolder(String parent, String name) => _run(() async {
    await _folder(parent);
    await _fs.createFolder(await _destination(parent, name));
  });

  Future<void> rename(
    String path,
    String name, {
    LibraryRelocation? onRelocated,
  }) => _run(() async {
    final folder = await _entryIsFolder(path);
    final target = await _destination(
      _parent(path),
      folder ? name : _pdfName(name),
      except: path,
    );
    if (target != path) {
      await _relocate([
        (path: path, target: target, folder: folder),
      ], onRelocated);
    }
  });

  Future<void> move(
    Iterable<String> paths,
    String destination, {
    LibraryRelocation? onRelocated,
  }) => _run(() async {
    await _folder(destination);
    final moves = <_Move>[];
    final names = <String>{};
    final selected = paths.toSet();
    for (final path in selected) {
      final folder = await _entryIsFolder(path);
      if (selected.any((other) => path.startsWith('$other/'))) {
        throw const LibraryException(LibraryError.movingFolderAndChild);
      }
      if (_parent(path) == destination) continue;
      if (destination == path || destination.startsWith('$path/')) {
        throw const LibraryException(LibraryError.movingIntoSelection);
      }
      final name = path.split('/').last;
      if (!names.add(name.toLowerCase())) {
        throw const LibraryException(LibraryError.duplicateName);
      }
      moves.add((
        path: path,
        target: await _destination(destination, name),
        folder: folder,
      ));
    }
    await _relocate(moves, onRelocated);
  });

  Future<void> _relocate(
    List<_Move> moves,
    LibraryRelocation? onRelocated,
  ) async {
    final documents = <String, PickedDocument>{};
    if (onRelocated != null) {
      for (final move in moves) {
        final entries = <String, bool>{};
        await _collect(move.path, move.folder, entries);
        for (final entry in entries.entries) {
          if (entry.value || !_pdf.hasMatch(entry.key)) continue;
          final target = move.target + entry.key.substring(move.path.length);
          documents[Uri.file(_fs.localPath(entry.key))
              .toString()] = PickedDocument(
            documentKey: Uri.file(_fs.localPath(target)).toString(),
            displayName: target.split('/').last,
          );
        }
      }
    }
    var completed = 0;
    try {
      for (final move in moves) {
        await _fs.rename(move.path, move.target, folder: move.folder);
        completed++;
      }
      if (documents.isNotEmpty) await onRelocated!(documents);
    } catch (_) {
      var rollbackFailed = false;
      for (final move in moves.take(completed).toList().reversed) {
        try {
          await _fs.rename(move.target, move.path, folder: move.folder);
        } catch (_) {
          rollbackFailed = true;
        }
      }
      if (rollbackFailed) {
        throw const LibraryException(LibraryError.partialMove);
      }
      rethrow;
    }
  }

  Future<void> _collect(
    String path,
    bool folder,
    Map<String, bool> entries,
  ) async {
    if (entries.containsKey(path)) return;
    if (folder) {
      for (final name in await _fs.children(path)) {
        if (name.isEmpty || name == '.' || name == '..' || name.contains('/')) {
          throw const LibraryException(LibraryError.cannotDelete);
        }
        final child = _join(path, name);
        final type = await _fs.type(child);
        if (type != FileSystemEntityType.directory &&
            type != FileSystemEntityType.file) {
          throw const LibraryException(LibraryError.cannotDelete);
        }
        await _collect(child, type == FileSystemEntityType.directory, entries);
      }
    }
    entries[path] = folder;
  }

  Future<Map<String, bool>> _deletionEntries(Iterable<String> paths) async {
    final entries = <String, bool>{};
    for (final path in paths) {
      await _collect(path, await _entryIsFolder(path), entries);
    }
    return entries;
  }

  Future<int> countForDeletion(Iterable<String> paths) =>
      _run(() async => (await _deletionEntries(paths)).length);

  Future<void> delete(Iterable<String> paths, {required int confirmedCount}) =>
      _run(() async {
        final entries = await _deletionEntries(paths);
        if (entries.length != confirmedCount) {
          throw const LibraryException(LibraryError.deletionContentsChanged);
        }
        try {
          for (final entry in entries.entries) {
            await _fs.delete(entry.key, folder: entry.value);
          }
        } catch (_) {
          throw const LibraryException(LibraryError.partialDelete);
        }
      });

  static String _pdfName(String name) {
    final stem = name.replaceFirst(_pdf, '');
    validateName(stem);
    final fullName = '$stem.pdf';
    validateName(fullName);
    return fullName;
  }

  Future<String> _copy(String sourcePath, String folder, String name) async {
    final fullName = _pdfName(name);
    final stem = fullName.substring(0, fullName.length - 4);
    var candidate = fullName;
    for (var number = 2; await _exists(folder, candidate); number++) {
      final suffix = ' ($number).pdf';
      final bytes = 255 - suffix.length;
      final prefix = StringBuffer();
      var length = 0;
      for (final character in stem.characters) {
        length += utf8.encode(character).length;
        if (length > bytes) break;
        prefix.write(character);
      }
      candidate = '${prefix.isEmpty ? 'PDF' : prefix}$suffix';
    }
    final target = _join(folder, candidate);
    await _fs.copyPdf(sourcePath, target);
    return target;
  }

  Future<String> duplicate(String path) => _run(() async {
    if (await _entryIsFolder(path)) {
      throw const LibraryException(LibraryError.pdfRequired);
    }
    return _copy(_fs.localPath(path), _parent(path), path.split('/').last);
  });

  /// The source is a local read path supplied by the OS picker.
  Future<String> importPdf(String sourcePath, String folder, String name) =>
      _run(() async {
        await _folder(folder);
        return _copy(sourcePath, folder, name);
      });

  Future<String> pdfPath(String path) => _run(() async {
    if (await _entryIsFolder(path)) {
      throw const LibraryException(LibraryError.pdfRequired);
    }
    return _fs.localPath(path);
  });
}
