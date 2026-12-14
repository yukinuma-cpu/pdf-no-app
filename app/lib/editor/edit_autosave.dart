import '../l10n/app_localizations.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../platform/file_access.dart';
import '../src/rust/api/editor_api.dart';

enum EditExit { discarded }

bool shouldClearEditDraft<T extends Object>(Object? result) =>
    result is T || result == EditExit.discarded;

enum EditKind { annotations, pages, forms }

enum AutosaveLimit { size, count }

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
  final _waiting = <EditAutosave>{};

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

  @override
  Future<List<EditDraft>> drafts() => _serial(() async {
    final pending = await recover(workspace: workspace);
    final drafts = <EditDraft>[];
    for (final slot in await _slots()) {
      final versions = await _versions(slot, pending);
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
    final waiting = _waiting.toList();
    _waiting.clear();
    for (final tracker in waiting) {
      unawaited(tracker._resume());
    }
  }

  Future<EditAutosave> track({
    required File source,
    required EditKind kind,
    required String documentKey,
    required String title,
    required Future<void> Function(String path) save,
    required VoidCallback onError,
    required void Function(AutosaveLimit reason) onLimit,
    EditDraft? restored,
  }) async {
    final sourceBytes = (await source.stat()).size;
    String? id = restored?.id;
    var lastAttempt = 0;
    late final EditAutosave tracker;
    tracker = EditAutosave(
      delay: EditAutosave.delayForSize(sourceBytes),
      minGap: EditAutosave.minGapForSize(sourceBytes),
      save: () => _serial(() async {
        if (sourceBytes > maxBytesPerDraft) throw AutosaveLimit.size;
        final pending = await recover(workspace: workspace);
        final versions = id == null
            ? <({int revision, String path, bool pending})>[]
            : await _versions(_slot(id!), pending);
        if (versions.isEmpty) {
          var occupied = 0;
          for (final slot in await _slots()) {
            if ((await _versions(slot, pending)).isNotEmpty) occupied++;
            if (occupied >= maxDrafts) break;
          }
          if (occupied >= maxDrafts) {
            _waiting.add(tracker);
            throw AutosaveLimit.count;
          }
        }
        _waiting.remove(tracker);
        if (id == null) {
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
        // Keep every recoverable generation until a replacement is committed.
        final revision =
            math.max(lastAttempt, versions.firstOrNull?.revision ?? 0) + 1;
        lastAttempt = revision;
        final output = File('${slot.path}/snapshot-$revision.pdf');
        await save(output.path);
        if (await output.length() > maxBytesPerDraft) {
          await output.delete();
          throw AutosaveLimit.size;
        }
        for (final previous in versions) {
          await _removeVersion(previous.path, previous.pending);
        }
      }),
      clear: () => _serial(() async {
        if (id case final id?) await _discard(id);
        id = null;
      }),
      onError: onError,
      onLimit: onLimit,
      onClose: () => _waiting.remove(tracker),
    );
    return tracker;
  }
}

class EditAutosave with WidgetsBindingObserver {
  EditAutosave({
    required this._save,
    required this._clear,
    required this._onError,
    this._onLimit,
    this._onClose,
    this.delay = const Duration(seconds: 5),
    this.minGap = Duration.zero,
  }) {
    WidgetsBinding.instance.addObserver(this);
  }

  final Future<void> Function() _save;
  final Future<void> Function() _clear;
  final VoidCallback _onError;
  final void Function(AutosaveLimit reason)? _onLimit;
  final VoidCallback? _onClose;
  final Duration delay;

  /// Minimum time between foreground save starts and deadline for dirty edits.
  /// Moving to the background still requests a save immediately.
  final Duration minGap;
  final _sinceSave = Stopwatch();
  static Duration delayForSize(int bytes) =>
      Duration(seconds: bytes < 8 * 1024 * 1024 ? 5 : 15);
  static Duration minGapForSize(int bytes) =>
      Duration(seconds: bytes < 8 * 1024 * 1024 ? 30 : 180);
  Future<bool> Function()? prepare;
  Timer? _timer;
  Timer? _deadline;
  Future<void>? _active;
  int _generation = 0;
  int _saved = 0;
  bool _closed = false;
  bool _background = false;
  bool _reported = false;
  bool _limitReported = false;
  bool _flushAfterSave = false;

  void changed() {
    if (_closed) return;
    _generation++;
    if (minGap > Duration.zero) {
      _deadline ??= Timer(minGap, () => unawaited(flush()));
    }
    activity();
  }

  void activity() {
    if (_closed || _saved == _generation) return;
    _timer?.cancel();
    if (_background) {
      unawaited(flush());
    } else {
      // Activity can defer an idle save, even while a save is in progress.
      // An expired deadline stays queued until that save finishes.
      if (_deadline?.isActive != false) _flushAfterSave = false;
      var wait = delay;
      if (_sinceSave.isRunning) {
        final gap = minGap - _sinceSave.elapsed;
        if (gap > wait) wait = gap;
      }
      _timer = Timer(wait, () => unawaited(flush()));
    }
  }

  Future<void> flush() async {
    _timer?.cancel();
    if (_closed || _saved == _generation) return;
    if (_active case final active?) {
      _flushAfterSave = true;
      await active;
      return;
    }
    _deadline?.cancel();
    _deadline = null;
    final generation = _generation;
    _sinceSave
      ..reset()
      ..start();
    final active =
        Future<void>.sync(() async {
          if (await prepare?.call() != false) await _save();
        }).then(
          (_) {
            _saved = generation;
            _reported = false;
          },
          onError: (Object error, StackTrace _) {
            if (_closed) return;
            if (error is AutosaveLimit) {
              if (!_limitReported) {
                _limitReported = true;
                _onLimit?.call(error);
              }
            } else if (!_reported) {
              _reported = true;
              _onError();
            }
          },
        );
    _active = active;
    await active;
    _active = null;
    if (_flushAfterSave) {
      _flushAfterSave = false;
      if (_generation != generation) await flush();
    }
  }

  Future<void> _resume() async {
    await _active;
    await flush();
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
    _deadline?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    await _active;
    _onClose?.call();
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
      SnackBar(content: Text(AppLocalizations.of(context).autosaveFailed)),
    );
  }
}

void showAutosaveLimit(
  BuildContext context,
  AutosaveLimit reason,
  int maxDrafts,
) {
  if (!context.mounted) return;
  final l10n = AppLocalizations.of(context);
  final message = switch (reason) {
    AutosaveLimit.size => l10n.autosavePdfTooLarge,
    AutosaveLimit.count => l10n.autosaveDraftLimit(maxDrafts),
  };
  ScaffoldMessenger.maybeOf(context)
      ?.showSnackBar(SnackBar(content: Text(message)));
}
