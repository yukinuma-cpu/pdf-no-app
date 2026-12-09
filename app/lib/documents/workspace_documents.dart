import 'dart:async';

import '../app_services.dart';
import '../platform/file_access.dart';
import '../workspace/workspace.dart';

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
  final _names = <String, String>{};
  final _sessions = <String, int?>{};
  final _closing = <String, Future<void>>{};
  final _positionTimers = <String, Timer>{};
  final _positionWrites = <String, Future<void>>{};

  String title(String key) => _names[key] ?? key;
  Future<String> path(ViewState view) => _reads[view.id]!.path;

  Future<Workspace> open(
    Workspace workspace,
    PickedDocument document,
    IdGen ids, {
    required bool restore,
  }) async {
    final key = document.documentKey;
    await _closing[key]?.then<void>((_) {}, onError: (Object _) {});
    final localPath = await services.opener.acquire(key);
    try {
      final first = !workspace.openDocumentKeys.contains(key);
      final position = restore
          ? await services.history.readingPosition(docKey: key)
          : null;
      final now = services.clock();
      final openId = first
          ? await services.history.recordOpen(
              docKey: key,
              displayName: document.displayName,
              nowMs: now.millisecondsSinceEpoch,
              utcOffsetMin: now.timeZoneOffset.inMinutes,
            )
          : _sessions[key];
      final id = ids();
      final updated = workspace.openDocument(
        key,
        () => id,
        page: position?.page ?? 0,
        zoom: position?.zoom,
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

  void addShared(ViewState view) {
    final key = view.documentKey;
    _reads[view.id] = _ViewRead(services.opener.acquire(key), _sessions[key]);
  }

  void schedulePosition(ViewState view, {required void Function() onError}) {
    final openId = _reads[view.id]?.openId;
    if (openId == null) return;
    final key = view.documentKey;
    _positionTimers.remove(key)?.cancel();
    _positionTimers[key] = Timer(const Duration(seconds: 2), () {
      _positionTimers.remove(key);
      final previous = _positionWrites[key] ?? Future<void>.value();
      final write = previous
          .then(
            (_) => services.history.savePosition(
              openId: openId,
              lastPage: view.page,
              lastZoom: view.zoom,
            ),
          )
          .catchError((Object _) => onError());
      _positionWrites[key] = write;
      unawaited(
        write.whenComplete(() {
          if (identical(_positionWrites[key], write)) {
            _positionWrites.remove(key);
          }
        }),
      );
    });
  }

  /// Returns cleanup to run after the removed PDF viewer has unmounted.
  Future<void> Function() remove(ViewState view, {required bool last}) {
    final read = _reads.remove(view.id);
    Future<void>? pendingPosition;
    if (last) {
      _positionTimers.remove(view.documentKey)?.cancel();
      pendingPosition = _positionWrites.remove(view.documentKey);
      _names.remove(view.documentKey);
      _sessions.remove(view.documentKey);
    }
    final closedAt = services.clock().millisecondsSinceEpoch;
    return () async {
      if (read == null) return;
      await read.path;
      try {
        if (last && read.openId != null) {
          await pendingPosition;
          await services.history.recordClose(
            openId: read.openId!,
            nowMs: closedAt,
            lastPage: view.page,
            lastZoom: view.zoom,
          );
        }
      } finally {
        await services.opener.release(view.documentKey);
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
