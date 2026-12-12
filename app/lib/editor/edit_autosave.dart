import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../platform/file_access.dart';
import '../src/rust/api/editor_api.dart';

enum EditKind { annotations, pages, forms }

enum OriginalStatus { unchanged, changed, unavailable }

typedef EditDraft = ({
  String id,
  EditKind kind,
  String documentKey,
  String title,
  String originalHash,
  String path,
});

abstract interface class EditRecovery {
  Future<List<EditDraft>> drafts();
  Future<OriginalStatus> originalStatus(EditDraft draft, FileAccessApi access);
  Future<void> discard(EditDraft draft);
}

class EditDraftStore implements EditRecovery {
  EditDraftStore(
    Directory support, {
    this.maxDrafts = 4,
    this.maxBytesPerDraft = 32 * 1024 * 1024,
    this.recover = recoverPdfSaves,
    this.discardCandidate = discardRecoveredPdf,
    this.hash = pdfContentHash,
  }) : root = Directory('${support.path}/edit-drafts'),
       workspace = '${support.path}/pdf-editor';

  final Directory root;
  final String workspace;
  final int maxDrafts;
  final int maxBytesPerDraft;
  final Future<List<PendingPdfEdit>> Function({String? workspace}) recover;
  final Future<void> Function({
    String? workspace,
    required String candidatePath,
  })
  discardCandidate;
  final Future<String> Function({required String path}) hash;
  Future<void> _queue = Future.value();

  Future<T> _serial<T>(Future<T> Function() operation) {
    final result = _queue.then((_) => operation());
    _queue = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Directory _slot(String id) => Directory('${root.path}/$id');
  static final _generation = RegExp(r'^snapshot-(\d+)\.pdf$');
  static final _slotName = RegExp(r'^draft-[a-zA-Z0-9_-]+$');

  Future<List<Directory>> _slots() async {
    await root.create(recursive: true);
    return [
      await for (final entry in root.list(followLinks: false))
        if (entry is Directory &&
            _slotName.hasMatch(
              entry.uri.pathSegments
                  .where((segment) => segment.isNotEmpty)
                  .last,
            ))
          entry,
    ];
  }

  int? _revision(String name) =>
      int.tryParse(_generation.firstMatch(name)?.group(1) ?? '');

  Future<List<({int revision, String path, bool pending})>> _versions(
    Directory slot,
    List<PendingPdfEdit> pending,
  ) async {
    final versions = [
      await for (final entry in slot.list(followLinks: false))
        if (entry is File)
          if (_revision(entry.uri.pathSegments.last) case final int revision)
            (revision: revision, path: entry.path, pending: false),
      for (final edit in pending)
        if (_revision(File(edit.targetPath).uri.pathSegments.last)
            case final int revision)
          if (await _sameSlot(slot, File(edit.targetPath).parent))
            (revision: revision, path: edit.candidatePath, pending: true),
    ];
    versions.sort((a, b) => b.revision.compareTo(a.revision));
    return versions;
  }

  Future<bool> _sameSlot(Directory slot, Directory target) async {
    // Rust canonicalizes the target directory before journaling it. The
    // platform support path can reach that directory through a system alias.
    try {
      return await FileSystemEntity.identical(slot.path, target.path);
    } on FileSystemException {
      return false;
    }
  }

  Future<void> _removeVersion(String path, bool pending) => pending
      ? discardCandidate(workspace: workspace, candidatePath: path)
      : File(path).delete().then<void>((_) {});

  Future<List<({int revision, String path, bool pending})>> _boundedVersions(
    Directory slot,
    List<PendingPdfEdit> pending,
  ) async {
    final retained = <({int revision, String path, bool pending})>[];
    for (final version in await _versions(slot, pending)) {
      if (await File(version.path).length() > maxBytesPerDraft) {
        await _removeVersion(version.path, version.pending);
      } else {
        retained.add(version);
      }
    }
    return retained;
  }

  @override
  Future<List<EditDraft>> drafts() => _serial(() async {
    final pending = await recover(workspace: workspace);
    final drafts = <EditDraft>[];
    for (final slot in await _slots()) {
      final versions = await _boundedVersions(slot, pending);
      EditDraft? draft;
      for (final version in versions) {
        try {
          final data = jsonDecode(
            await File('${slot.path}/source.json').readAsString(),
          ) as Map<String, dynamic>;
          draft = (
            id: slot.uri.pathSegments.where((s) => s.isNotEmpty).last,
            kind: EditKind.values.byName(data['kind'] as String),
            documentKey: data['key'] as String,
            title: data['title'] as String,
            originalHash: data['sha256'] as String,
            path: version.path,
          );
        } on FormatException {
          // Leave the checkpoint on disk if its metadata cannot be read.
        } on TypeError {
          // Treat malformed metadata like an unreadable sidecar.
        } on ArgumentError {
          // Unknown editor kind.
        } on FileSystemException {
          // A missing sidecar must not prevent other drafts from opening.
        }
        break;
      }
      if (draft != null) {
        drafts.add(draft);
      } else if (versions.isEmpty) {
        await slot.delete(recursive: true);
      }
    }
    return drafts;
  });

  @override
  Future<OriginalStatus> originalStatus(
    EditDraft draft,
    FileAccessApi access,
  ) async {
    try {
      final input = await access.openForRead(draft.documentKey);
      try {
        return await hash(path: input.path) == draft.originalHash
            ? OriginalStatus.unchanged
            : OriginalStatus.changed;
      } finally {
        await access.close(input.handleId);
      }
    } catch (_) {
      return OriginalStatus.unavailable;
    }
  }

  @override
  Future<void> discard(EditDraft draft) => _serial(() => _discard(draft.id));

  Future<void> _discard(String id) async {
    if (!_slotName.hasMatch(id)) throw ArgumentError.value(id);
    final slot = _slot(id);
    if (!await slot.exists()) return;
    final pending = await recover(workspace: workspace);
    for (final version in await _versions(slot, pending)) {
      if (version.pending) await _removeVersion(version.path, true);
    }
    await slot.delete(recursive: true);
  }

  EditAutosave track({
    required File source,
    required EditKind kind,
    required String documentKey,
    required String title,
    required Future<void> Function(String path) save,
    required VoidCallback onError,
    EditDraft? restored,
  }) {
    String? id = restored?.id;
    var lastAttempt = 0;
    return EditAutosave(
      save: () => _serial(() async {
        if (id == null) {
          if ((await _slots()).length >= maxDrafts ||
              await source.length() > maxBytesPerDraft) {
            throw StateError('Edit draft capacity exceeded');
          }
          final originalHash = await hash(path: source.path);
          final slot = await root.createTemp('draft-');
          try {
            await File('${slot.path}/source.json').writeAsString(
              jsonEncode({
                'kind': kind.name,
                'key': documentKey,
                'title': title,
                'sha256': originalHash,
              }),
              flush: true,
            );
          } catch (_) {
            await slot.delete(recursive: true);
            rethrow;
          }
          id = slot.uri.pathSegments.where((s) => s.isNotEmpty).last;
        }
        final slot = _slot(id!);
        final pending = await recover(workspace: workspace);
        final versions = await _boundedVersions(slot, pending);
        // The newest complete or recoverable generation stays available until
        // its replacement finishes. Retrying a failed save cannot grow the slot.
        for (final version in versions.skip(1)) {
          await _removeVersion(version.path, version.pending);
        }
        final revision =
            math.max(lastAttempt, versions.firstOrNull?.revision ?? 0) + 1;
        lastAttempt = revision;
        final output = File('${slot.path}/snapshot-$revision.pdf');
        await save(output.path);
        if (await output.length() > maxBytesPerDraft) {
          await output.delete();
          throw StateError('Edit draft capacity exceeded');
        }
        if (versions.isNotEmpty) {
          final previous = versions.first;
          await _removeVersion(previous.path, previous.pending);
        }
      }),
      clear: () => _serial(() async {
        if (id case final id?) await _discard(id);
      }),
      onError: onError,
    );
  }
}

class EditAutosave with WidgetsBindingObserver {
  EditAutosave({
    required this._save,
    required this._clear,
    required this._onError,
    this.delay = const Duration(seconds: 2),
  }) {
    WidgetsBinding.instance.addObserver(this);
  }

  final Future<void> Function() _save;
  final Future<void> Function() _clear;
  final VoidCallback _onError;
  final Duration delay;
  Future<bool> Function()? prepare;
  Timer? _timer;
  Future<void>? _active;
  int _generation = 0;
  int _saved = 0;
  bool _closed = false;
  bool _background = false;
  bool _reported = false;

  void changed() {
    if (_closed) return;
    _generation++;
    activity();
  }

  void activity() {
    if (_closed || _saved == _generation) return;
    _timer?.cancel();
    if (_background) {
      unawaited(flush());
    } else {
      _timer = Timer(delay, () => unawaited(flush()));
    }
  }

  Future<void> flush() async {
    _timer?.cancel();
    if (_closed || _saved == _generation) return;
    if (_active case final active?) {
      await active;
      return;
    }
    final generation = _generation;
    final active =
        Future<void>.sync(() async {
          if (await prepare?.call() != false) await _save();
        }).then(
          (_) {
            _saved = generation;
            _reported = false;
          },
          onError: (Object error, StackTrace _) {
            if (!_reported) {
              _reported = true;
              _onError();
            }
          },
        );
    _active = active;
    await active;
    _active = null;
    if (_generation != generation) activity();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _background =
        state == AppLifecycleState.hidden || state == AppLifecycleState.paused;
    if (_background) unawaited(flush());
  }

  Future<void> close({required bool clear}) async {
    _closed = true;
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    await _active;
    if (clear) {
      try {
        await _clear();
      } catch (_) {
        _onError();
      }
    }
  }
}

class EditActivity extends StatelessWidget {
  const EditActivity({super.key, required this.autosave, required this.child});

  final EditAutosave? autosave;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tracker = autosave;
    if (tracker == null) return child;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => tracker.activity(),
      onPointerMove: (_) => tracker.activity(),
      onPointerUp: (_) => tracker.activity(),
      onPointerSignal: (_) => tracker.activity(),
      child: child,
    );
  }
}

void showAutosaveError(BuildContext context) {
  if (context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(content: Text('編集を自動保存できませんでした。必要に応じて別名で保存してください。')),
    );
  }
}
