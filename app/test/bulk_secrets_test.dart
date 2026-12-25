import 'package:fixnum/fixnum.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart';
import 'package:shard/data/rpc/endpoint.dart';
import 'package:shard/data/rpc/gen/shard.pbgrpc.dart' as pb;
import 'package:shard/presentation/common/hm.dart';
import 'package:shard/presentation/core/core_cubit.dart';
import 'package:shard/presentation/secrets/secrets_screen.dart';

class _NoLauncher extends Fake implements CoreLauncher {}

class _Reply<T> extends Fake implements ResponseFuture<T> {
  _Reply(T value) : _f = Future.value(value);

  final Future<T> _f;

  @override
  Future<S> then<S>(dynamic Function(T) onValue, {Function? onError}) => _f.then<S>((v) async => await onValue(v) as S, onError: onError);
}

class _Api extends Fake implements pb.ShardClient {
  final entries = [
    for (final t in ['alpha', 'beta', 'gamma']) pb.SecretEntry(id: t, title: t, kind: pb.SecretKind.SECRET_PASSWORD, updatedUnix: Int64(1)),
  ];
  pb.MoveSecretsRequest? moved;
  pb.DeleteSecretsRequest? deleted;
  var groups = [pb.SecretGroup(id: 'g', name: 'Work')];

  @override
  ResponseFuture<pb.SecretsReply> listSecrets(pb.Empty request, {CallOptions? options}) =>
      _Reply(pb.SecretsReply(groups: groups, entries: entries));

  @override
  ResponseFuture<pb.SecretsChangedReply> moveSecrets(pb.MoveSecretsRequest request, {CallOptions? options}) {
    moved = request;
    return _Reply(pb.SecretsChangedReply(changed: request.ids.length));
  }

  @override
  ResponseFuture<pb.SecretsChangedReply> deleteSecrets(pb.DeleteSecretsRequest request, {CallOptions? options}) {
    deleted = request;
    entries.removeWhere((e) => request.ids.contains(e.id));
    return _Reply(pb.SecretsChangedReply(changed: request.ids.length));
  }
}

class _Core extends CoreCubit {
  _Core(this._api, {bool ready = true}) : super(_NoLauncher()) {
    emit(CoreState(state: pb.State(ready: ready)));
  }

  final _Api _api;

  @override
  pb.ShardClient get api => _api;
}

Future<void> _show(WidgetTester tester, _Core core, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: BlocProvider<CoreCubit>.value(
        value: core,
        child: const Scaffold(body: SecretsScreen()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _box(String entry) => find.byType(HmCheckbox).at(1 + ['alpha', 'beta', 'gamma'].indexOf(entry));

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('many groups on a desktop: they scroll, the title and the new-group button stay', (tester) async {
    final api = _Api()..groups = [for (var i = 0; i < 40; i++) pb.SecretGroup(id: 'g$i', name: 'Group $i')];
    await _show(tester, _Core(api), const Size(1280, 500));
    expect(tester.takeException(), isNull);
    final add = find.text('New group');
    expect(add, findsOneWidget);
    expect(tester.getRect(add).bottom, lessThanOrEqualTo(500));
    final title = tester.getRect(find.text('GROUPS'));
    await tester.drag(find.text('Group 3'), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.text('GROUPS')), title);
    expect(tester.getRect(add).bottom, lessThanOrEqualTo(500));
  });

  for (final size in const [Size(1280, 800), Size(360, 800)]) {
    final at = 'at ${size.width.toInt()} px';

    testWidgets('moves the ticked entries $at', (tester) async {
      final api = _Api();
      await _show(tester, _Core(api), size);
      expect(find.text('Move to group'), findsNothing);
      await _tap(tester, _box('alpha'));
      await _tap(tester, _box('gamma'));
      expect(find.text('Selected: 2'), findsOneWidget);
      await tester.tap(find.text('Move to group'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Work').last);
      await tester.pumpAndSettle();
      expect(api.moved!.ids, unorderedEquals(['alpha', 'gamma']));
      expect(api.moved!.groupId, 'g');
      expect(find.text('Move to group'), findsNothing); // nothing ticked any more
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10)); // the toast goes
    });

    testWidgets('moves out of a group $at', (tester) async {
      final api = _Api();
      await _show(tester, _Core(api), size);
      await _tap(tester, _box('beta'));
      await tester.tap(find.text('Move to group'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('No group').last);
      await tester.pumpAndSettle();
      expect(api.moved!.groupId, '');
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('never deletes what the search hides $at', (tester) async {
      final api = _Api();
      await _show(tester, _Core(api), size);
      await _tap(tester, find.byType(HmCheckbox).first); // all
      expect(find.text('Selected: 3'), findsOneWidget);
      await tester.ensureVisible(find.byType(TextField).first);
      await tester.enterText(find.byType(TextField).first, 'bet');
      await tester.pumpAndSettle();
      expect(find.text('Selected: 1'), findsOneWidget);
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();
      expect(api.deleted, isNull); // asked first
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();
      expect(api.deleted!.ids, ['beta']);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('has no checkboxes while read only $at', (tester) async {
      await _show(tester, _Core(_Api(), ready: false), size);
      expect(find.text('alpha'), findsOneWidget);
      expect(find.byType(HmCheckbox), findsNothing);
    });
  }
}
