import 'dart:async';

import '../app_services.dart';
import '../platform/file_access.dart';
import '../workspace/workspace.dart';
import '../workspace/workspace_store.dart';

class _ViewRead {
  const _ViewRead(this.path, this.openId);

  final Future<String> path;
  final int? openId;
}

/// Owns the reads for all workspace views, including tabs hidden by navigation.
class WorkspaceDocuments {
  WorkspaceDocuments(this.services);

  final AppServices services;
  final _reads = <String, _ViewRead>{};
  final _revisions = <String, Object>{};
  final _names = <String, String>{};
  final _sessions = <String, int?>{};
  final _closing = <String, Future<void>>{};
  final _positionTimers = <int, Timer>{};
  final _positionWrites = <int, Future<void>>{};
  final _unrecorded = <String>{};

  String title(String key) => _names[key] ?? key;
  Future<String> path(ViewState view) => (_reads[view.id] ??= _ViewRead(
    services.opener.acquire(view.documentKey),
    _sessions[view.documentKey],
  )).path;

  Future<void> retry(ViewState view) async {
    final read = _reads[view.id];
    if (read == null) return;
    try {
      await read.path;
    } on Exception {
      if (identical(_reads[view.id], read)) _reads.remove(view.id);
    }
  }

  Object? revision(String key) => _revisions[key];

  Future<Future<void> Function()> reload(
    String key,
    Iterable<ViewState> views,
  ) async {
    final refreshed = await services.opener.refresh(key);
    _revisions[key] = Object();
    for (final view in views) {
      final read = _reads[view.id];
      if (view.documentKey == key && read != null) {
        _reads[view.id] = _ViewRead(refreshed.path, read.openId);
      }
    }
    return refreshed.closePrevious;
  }

  Future<int?> _recordOpen(String key, String name) {
    final now = services.clock();
    return services.history.recordOpen(
      docKey: key,
      displayName: name,
      nowMs: now.millisecondsSinceEpoch,
      utcOffsetMin: now.timeZoneOffset.inMinutes,
    );
  }

  /// The library has moved the files and can still roll back on failure.
  Future<Workspace> relocate(
    Workspace workspace,
    Map<String, PickedDocument> changes,
  ) async {
    final views = workspace.allViews
        .where((view) => changes.containsKey(view.documentKey))
        .toList();
    final acquired = <String, Future<String>>{};
    try {
      for (final target in changes.values) {
        if (workspace.openDocumentKeys.contains(target.documentKey)) {
          throw StateError('The destination already has an open tab.');
        }
        await _closing[target.documentKey];
      }
      for (final view in views) {
        final target = changes[view.documentKey]!.documentKey;
        final path = await services.opener.acquire(target);
        acquired[view.id] = Future.value(path);
      }
      await services.history.relocateDocuments(changes);
    } catch (_) {
      for (final view in views) {
        if (acquired.containsKey(view.id)) {
          await _releaseRelocated(changes[view.documentKey]!.documentKey);
        }
      }
      rethrow;
    }

    for (final key in views.map((view) => view.documentKey).toSet()) {
      final target = changes[key]!;
      _names.remove(key);
      _names[target.documentKey] = target.displayName;
      _sessions[target.documentKey] = _sessions.remove(key);
      _revisions.remove(key);
      _revisions[target.documentKey] = Object();
      if (_unrecorded.remove(key)) _unrecorded.add(target.documentKey);
    }
    for (final view in views) {
      final previous = _reads[view.id];
      _reads[view.id] = _ViewRead(
        acquired[view.id]!,
        _sessions[changes[view.documentKey]!.documentKey],
      );
      if (previous != null) {
        try {
          await previous.path;
          await _releaseRelocated(view.documentKey);
        } on Exception {
          // A failed acquire has no handle to release.
        }
      }
    }
    return workspace.mapViews((view) {
      final target = changes[view.documentKey];
      return target == null
          ? view
          : view.copyWith(documentKey: target.documentKey);
    });
  }

  Future<void> _releaseRelocated(String key) async {
    try {
      await services.opener.release(key);
    } on Exception {
      // The opener has removed the reference. A close failure cannot undo
      // committed history or prevent the replacement reads from being used.
    }
  }

  Workspace restore(WorkspaceSnapshot snapshot) {
    for (final key in snapshot.workspace.openDocumentKeys) {
      _unrecorded.add(key);
      _names[key] = snapshot.names[key] ?? key;
    }
    return snapshot.workspace;
  }

  /// 復元後まだ履歴に記録していない文書を記録し、各ビューに openId を割り当てる。
  Future<void> recordRestored(Workspace workspace) async {
    if (_unrecorded.isEmpty) return;
    final keys = _unrecorded.toList();
    _unrecorded.clear();
    for (final key in keys) {
      if (!workspace.openDocumentKeys.contains(key)) continue;
      int? openId;
      try {
        openId = await _recordOpen(key, _names[key] ?? key);
      } on Exception {
        // 履歴の保存に失敗しても閲覧は続ける。
      }
      _sessions[key] = openId;
      for (final view in workspace.allViews) {
        final read = _reads[view.id];
        if (view.documentKey == key && read != null) {
          _reads[view.id] = _ViewRead(read.path, openId);
        }
      }
    }
  }

  Future<Workspace> open(
    Workspace workspace,
    PickedDocument document,
    IdGen ids, {
    required bool restore,
    ViewState? positionFrom,
  }) async {
    final key = document.documentKey;
    await _closing[key]?.then<void>((_) {}, onError: (Object _) {});
    final localPath = await services.opener.acquire(key);
    try {
      final first = !workspace.openDocumentKeys.contains(key);
      final position = restore
          ? await services.history.readingPosition(docKey: key)
          : null;
      final openId = first
          ? await _recordOpen(key, document.displayName)
          : _sessions[key];
      final id = ids();
      final updated = workspace.openDocument(
        key,
        () => id,
        page: positionFrom?.page ?? position?.page ?? 0,
        zoom: positionFrom?.savedZoom ?? position?.zoom,
      );
      _sessions[key] = openId;
      _names[key] = document.displayName;
      _reads[id] = _ViewRead(Future.value(localPath), openId);
      return updated;
    } catch (_) {
      await services.opener.release(key);
      rethrow;
    }
  }

  void schedulePosition(ViewState view, {required void Function() onError}) {
    final openId = _reads[view.id]?.openId;
    if (openId == null) return;
    _positionTimers.remove(openId)?.cancel();
    _positionTimers[openId] = Timer(const Duration(seconds: 2), () {
      _positionTimers.remove(openId);
      final previous = _positionWrites[openId] ?? Future<void>.value();
      final write = previous
          .then(
            (_) => services.history.savePosition(
              openId: openId,
              lastPage: view.page,
              lastZoom: view.zoom,
            ),
          )
          .catchError((Object _) => onError());
      _positionWrites[openId] = write;
      unawaited(
        write.whenComplete(() {
          if (identical(_positionWrites[openId], write)) {
            _positionWrites.remove(openId);
          }
        }),
      );
    });
  }

  /// Returns cleanup to run after the removed PDF viewer has unmounted.
  Future<void> Function() remove(ViewState view, {required bool last}) {
    final read = _reads.remove(view.id);
    final openId = read?.openId ?? _sessions[view.documentKey];
    Future<void>? pendingPosition;
    if (last) {
      _positionTimers.remove(openId)?.cancel();
      pendingPosition = _positionWrites.remove(openId);
      _names.remove(view.documentKey);
      _revisions.remove(view.documentKey);
      _sessions.remove(view.documentKey);
      _unrecorded.remove(view.documentKey);
    }
    final closedAt = services.clock().millisecondsSinceEpoch;
    return () async {
      var acquired = false;
      if (read != null) {
        try {
          await read.path;
          acquired = true;
        } on Exception {
          // A failed acquire has no handle to release.
        }
      }
      try {
        if (last && openId != null) {
          await pendingPosition;
          await services.history.recordClose(
            openId: openId,
            nowMs: closedAt,
            lastPage: view.page,
            lastZoom: view.zoom,
          );
        }
      } finally {
        if (acquired) await services.opener.release(view.documentKey);
        if (last && Uri.tryParse(view.documentKey)?.scheme == 'file') {
          await services.fileAccess.forget(view.documentKey);
        }
      }
    };
  }

  Future<void> close(
    ViewState view, {
    required bool last,
    required Future<void> afterUnmount,
  }) async {
    final cleanup = remove(view, last: last);
    final pending = afterUnmount.then((_) => cleanup());
    if (last) _closing[view.documentKey] = pending;
    try {
      await pending;
    } finally {
      if (identical(_closing[view.documentKey], pending)) {
        _closing.remove(view.documentKey);
      }
    }
  }
}
