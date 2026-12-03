import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Copies of vault files downloaded to open or save them (phones). They live
/// in the app's cache: removed at start, and an opened copy is replaced by
/// the next one opened, so big files do not pile up.
class LocalCopies {
  static const _open = 'shard-open';
  static const _save = 'shard-save';

  // Copies being downloaded now (paths): never removed while running.
  static final _busy = <String>{};

  /// Removes the copies of the last run.
  static Future<void> clean({Directory? root}) async {
    final base = root ?? await getTemporaryDirectory();
    for (final name in [_open, _save]) {
      try {
        await Directory(p.join(base.path, name)).delete(recursive: true);
      } catch (_) {} // not there
    }
  }

  /// Downloads a copy to open with [fetch] (which writes the given path) and
  /// returns its path. The copies opened before are removed unless another
  /// download runs.
  static Future<String> forOpen(String name, Future<void> Function(String path) fetch, {Directory? root}) =>
      _fetch(_open, name, fetch, root: root, prune: true);

  /// Downloads a copy to save elsewhere; the caller deletes it when done.
  static Future<String> forSave(String name, Future<void> Function(String path) fetch, {Directory? root}) =>
      _fetch(_save, '${DateTime.now().microsecondsSinceEpoch}-$name', fetch, root: root, prune: false);

  static Future<String> _fetch(String sub, String name, Future<void> Function(String) fetch, {Directory? root, required bool prune}) async {
    final dir = Directory(p.join((root ?? await getTemporaryDirectory()).path, sub));
    await dir.create(recursive: true);
    final local = p.join(dir.path, name);
    if (prune && _busy.isEmpty) {
      await for (final f in dir.list()) {
        if (f.path != local) await f.delete(recursive: true).catchError((_) => f);
      }
    }
    _busy.add(local);
    try {
      await fetch(local);
    } finally {
      _busy.remove(local);
    }
    return local;
  }

  static const _ch = MethodChannel('dev.selfhold.shard/save');

  /// Android: asks where to save [name] (the system picker). Null: cancelled.
  static Future<String?> pickSaveTarget(String name) => _ch.invokeMethod<String>('pick', {'name': name});

  /// Android: copies the local file [path] to the picked [uri].
  static Future<void> writeTo(String uri, String path) => _ch.invokeMethod<void>('write', {'uri': uri, 'path': path});

  /// Android: removes the picked document again (saving failed).
  static Future<void> discard(String uri) => _ch.invokeMethod<void>('discard', {'uri': uri});
}
