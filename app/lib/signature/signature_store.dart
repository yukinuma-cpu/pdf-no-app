import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../platform/file_access.dart';
import 'signature.dart';

class SignatureLibrary {
  const SignatureLibrary({
    this.entries = const [],
    this.explanationSeen = false,
    this.loadFailed = false,
  });

  final List<HandwrittenSignature> entries;
  final bool explanationSeen;
  final bool loadFailed;
}

class SignatureStore {
  SignatureStore(
    this._openFile, {
    Future<void> Function(String)? excludeFromBackup,
  }) : _excludeFromBackup = excludeFromBackup;

  static final local = SignatureStore(
    () async {
      final support = await getApplicationSupportDirectory();
      return File('${support.path}${Platform.pathSeparator}signatures.json');
    },
    excludeFromBackup: Platform.isIOS
        ? const FileAccess().excludeFromBackup
        : null,
  );

  static const maxFileBytes = 4 * 1024 * 1024;
  static const maxEntries = 10;
  static const _version = 1;

  final Future<File> Function() _openFile;
  final Future<void> Function(String)? _excludeFromBackup;
  Future<void> _pending = Future.value();

  bool _loadFailurePending = false;

  Future<SignatureLibrary> load() => _serialize(() async {
    final library = await _read(await _openFile());
    final loadFailed = _loadFailurePending;
    _loadFailurePending = false;
    return SignatureLibrary(
      entries: library.entries,
      explanationSeen: library.explanationSeen,
      loadFailed: loadFailed,
    );
  });

  Future<SignatureLibrary> _read(File file) async {
    if (!await file.exists()) return const SignatureLibrary();
    try {
      if (await file.length() > maxFileBytes) {
        throw const FormatException('Signature library exceeds the size limit');
      }
      final json = jsonDecode(utf8.decode(await file.readAsBytes()));
      if (json is! Map ||
          json['version'] != _version ||
          json['entries'] is! List) {
        throw const FormatException('Invalid signature library');
      }
      final entries = (json['entries'] as List)
          .take(maxEntries)
          .map(HandwrittenSignature.fromJson)
          .toList(growable: false);
      return SignatureLibrary(
        entries: List.unmodifiable(entries),
        explanationSeen: json['explanationSeen'] == true,
      );
    } on FormatException {
      await _quarantine(file);
    } on ArgumentError {
      await _quarantine(file);
    } on TypeError {
      await _quarantine(file);
    } on FileSystemException {
      await _quarantine(file);
    }
    return const SignatureLibrary();
  }

  Future<void> _quarantine(File file) async {
    final separator = Platform.pathSeparator;
    final directory = Directory(
      '${file.parent.path}${separator}signatures_corrupt',
    );
    await directory.create();
    await _excludeFromBackup?.call(directory.path);
    // Use a Windows-safe UTC timestamp and preserve previous quarantined files.
    var now = DateTime.now().toUtc();
    while (true) {
      final timestamp = now.toIso8601String().replaceAll(':', '');
      final path =
          '${directory.path}${separator}signatures.corrupt-$timestamp.json';
      if (!await File(path).exists()) {
        await file.rename(path);
        _loadFailurePending = true;
        return;
      }
      now = now.add(const Duration(microseconds: 1));
    }
  }

  Future<void> add(HandwrittenSignature signature) async {
    HandwrittenSignature.validate(signature.aspectRatio, signature.strokes);
    await _update((library) {
      if (library.entries.length >= maxEntries) {
        throw StateError('署名は10件まで保存できます');
      }
      return SignatureLibrary(
        entries: [signature, ...library.entries],
        explanationSeen: library.explanationSeen,
      );
    });
  }

  Future<void> delete(HandwrittenSignature signature) => _update((library) {
    final entries = library.entries.toList();
    final encoded = jsonEncode(signature);
    final index = entries.indexWhere((entry) => jsonEncode(entry) == encoded);
    if (index >= 0) entries.removeAt(index);
    return SignatureLibrary(
      entries: entries,
      explanationSeen: library.explanationSeen,
    );
  });

  Future<void> markExplanationSeen() => _update(
    (library) =>
        SignatureLibrary(entries: library.entries, explanationSeen: true),
  );

  Future<void> _update(SignatureLibrary Function(SignatureLibrary) change) =>
      _serialize(() async {
        final file = await _openFile();
        final library = change(await _read(file));
        await file.parent.create(recursive: true);
        final temporary = File('${file.path}.tmp');
        final bytes = utf8.encode(
          jsonEncode({
            'version': _version,
            'entries': library.entries,
            'explanationSeen': library.explanationSeen,
          }),
        );
        if (bytes.length > maxFileBytes) {
          throw StateError('署名の保存容量を超えました');
        }
        await temporary.writeAsBytes(bytes, flush: true);
        await temporary.rename(file.path);
        try {
          await _excludeFromBackup?.call(file.path);
        } catch (_) {
          debugPrint('Failed to exclude the signature store from backup.');
        }
      });
  Future<T> _serialize<T>(Future<T> Function() action) {
    final operation = _pending.then((_) => action());
    _pending = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }
}
