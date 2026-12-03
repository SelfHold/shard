import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shard/data/local_copies.dart';

Future<void> _write(String path, String text) => File(path).writeAsString(text);

void main() {
  late Directory root;
  setUp(() async => root = await Directory.systemTemp.createTemp('copies'));
  tearDown(() => root.delete(recursive: true));

  test('an opened copy replaces the ones before, but not while another downloads', () async {
    final a = await LocalCopies.forOpen('a.pdf', (path) => _write(path, 'a'), root: root);
    final b = await LocalCopies.forOpen('b.pdf', (path) => _write(path, 'b'), root: root);
    expect(File(a).existsSync(), isFalse);
    expect(File(b).readAsStringSync(), 'b');

    final slow = Completer<void>();
    String? partial;
    final c = LocalCopies.forOpen('c.mkv', (path) async {
      partial = path;
      await _write(path, 'c');
      await slow.future;
    }, root: root);
    while (partial == null || !File(partial!).existsSync()) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    final d = await LocalCopies.forOpen('d.txt', (path) => _write(path, 'd'), root: root);
    expect(File(partial!).existsSync(), isTrue, reason: 'kept while it downloads');
    slow.complete();
    expect(File(await c).readAsStringSync(), 'c');
    expect(File(d).existsSync(), isTrue);
    final e = await LocalCopies.forOpen('e.txt', (path) => _write(path, 'e'), root: root);
    expect(File(partial!).existsSync() || File(d).existsSync(), isFalse);
    expect(File(e).existsSync(), isTrue);
  });

  test('copies to save are not pruned, and start-up removes all copies', () async {
    final s1 = await LocalCopies.forSave('x.zip', (path) => _write(path, '1'), root: root);
    final s2 = await LocalCopies.forSave('x.zip', (path) => _write(path, '2'), root: root);
    expect(s1, isNot(s2));
    await LocalCopies.forOpen('y.pdf', (path) => _write(path, 'y'), root: root);
    expect(File(s1).existsSync() && File(s2).existsSync(), isTrue);

    await LocalCopies.clean(root: root);
    expect(Directory(p.join(root.path, 'shard-open')).existsSync(), isFalse);
    expect(Directory(p.join(root.path, 'shard-save')).existsSync(), isFalse);
  });

  test('a failed download leaves nothing busy', () async {
    await expectLater(LocalCopies.forOpen('e.pdf', (_) async => throw StateError('offline'), root: root), throwsStateError);
    final f = await LocalCopies.forOpen('f.pdf', (path) => _write(path, 'f'), root: root);
    final g = await LocalCopies.forOpen('g.pdf', (path) => _write(path, 'g'), root: root);
    expect(File(f).existsSync(), isFalse);
    expect(File(g).existsSync(), isTrue);
  });
}
