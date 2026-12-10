import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'workspace.dart';

class WorkspaceSnapshot {
  const WorkspaceSnapshot(this.workspace, this.names);

  final Workspace workspace;
  final Map<String, String> names;
}

class JsonWorkspaceStore {
  JsonWorkspaceStore(this.file);

  final File file;

  Future<WorkspaceSnapshot?> load() async {
    try {
      if (!await file.exists()) return null;
      final json =
          jsonDecode(await file.readAsString()) as Map<String, Object?>;
      final workspace = Workspace.fromJson(json);
      final ids = <String>{};
      if (!workspace.nodeIds.every(ids.add) ||
          !workspace.allViews.every(
            (view) =>
                ids.add(view.id) &&
                view.page >= 0 &&
                view.zoom.isFinite &&
                view.zoom > 0 &&
                view.scrollX.isFinite &&
                view.scrollY.isFinite,
          ) ||
          !workspace.floats.every(
            (window) =>
                window.x.isFinite &&
                window.y.isFinite &&
                window.width.isFinite &&
                window.width > 0 &&
                window.height.isFinite &&
                window.height > 0,
          ) ||
          !_validPane(workspace.root) ||
          workspace.groupById(workspace.focusedGroupId) == null) {
        return null;
      }
      final names = (json['names'] as Map<String, Object?>? ?? const {});
      return WorkspaceSnapshot(workspace, {
        for (final entry in names.entries)
          if (entry.value is String) entry.key: entry.value as String,
      });
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    } on RangeError {
      return null;
    } on UnsupportedError {
      return null;
    } on StackOverflowError {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  bool _validPane(PaneNode node) =>
      node is! Split ||
      (node.ratio > 0 &&
          node.ratio < 1 &&
          _validPane(node.first) &&
          _validPane(node.second));

  Future<void> save(WorkspaceSnapshot snapshot) async {
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({...snapshot.workspace.toJson(), 'names': snapshot.names}),
      flush: true,
    );
    await temporary.rename(file.path);
  }
}

class WorkspaceAutosave {
  WorkspaceAutosave({
    required this.store,
    required this.onError,
    this.delay = const Duration(seconds: 1),
  });

  final JsonWorkspaceStore store;
  final void Function(Object) onError;
  final Duration delay;
  Timer? _timer;
  WorkspaceSnapshot? _pending;
  Future<void> _writing = Future.value();

  void schedule(WorkspaceSnapshot snapshot) {
    _pending = snapshot;
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(flush()));
  }

  Future<void> flush() {
    _timer?.cancel();
    _timer = null;
    final snapshot = _pending;
    if (snapshot == null) return _writing;
    _pending = null;
    return _writing = _writing.then((_) async {
      try {
        await store.save(snapshot);
      } catch (error) {
        onError(error);
      }
    });
  }
}
