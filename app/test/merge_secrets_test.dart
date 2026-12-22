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

const _pw = pb.SecretKind.SECRET_PASSWORD;

class _Api extends Fake implements pb.ShardClient {
  final full = {
    'mail': pb.SecretEntry(id: 'mail', version: 'v1', kind: _pw, title: 'Mail', username: 'me', password: 'first-pw'),
    'old': pb.SecretEntry(id: 'old', version: 'v2', kind: _pw, title: 'Mail old', username: 'me', password: 'second-pw'),
    'acc': pb.SecretEntry(id: 'acc', version: 'v3', kind: _pw, title: 'Bank', hasTotp: true, totpSecret: 'JBSWY3DPEHPK3PXP'),
    'box': pb.SecretEntry(id: 'box', version: 'v4', kind: pb.SecretKind.SECRET_SERVER, title: 'box', url: '10.0.0.1'),
    'graf': pb.SecretEntry(id: 'graf', version: 'v5', kind: _pw, title: 'Grafana', serverId: 'box'),
  };
  pb.MergeSecretsRequest? merged;

  @override
  ResponseFuture<pb.SecretsReply> listSecrets(pb.Empty request, {CallOptions? options}) => _Reply(
    pb.SecretsReply(
      entries: [
        for (final e in full.values)
          pb.SecretEntry(
            id: e.id,
            version: e.version,
            kind: e.kind,
            title: e.title,
            username: e.username,
            url: e.url,
            hasTotp: e.hasTotp,
            serverId: e.serverId,
            updatedUnix: Int64(1),
          ),
      ],
    ),
  );

  @override
  ResponseFuture<pb.SecretEntry> getSecret(pb.IdRequest request, {CallOptions? options}) => _Reply(full[request.id]!.deepCopy());

  @override
  ResponseFuture<pb.TotpCodesReply> totpCodes(pb.Empty request, {CallOptions? options}) => _Reply(
    pb.TotpCodesReply(
      nowUnix: Int64(1000),
      codes: [pb.TotpCode(id: 'acc', code: '123456', next: '654321', period: 30, expiresUnix: Int64(1020))],
    ),
  );

  @override
  ResponseFuture<pb.SecretEntry> mergeSecrets(pb.MergeSecretsRequest request, {CallOptions? options}) {
    merged = request.deepCopy();
    return _Reply(pb.SecretEntry(id: request.into.id, title: request.into.title));
  }
}

class _Core extends CoreCubit {
  _Core(this._api) : super(_NoLauncher()) {
    emit(CoreState(state: pb.State(ready: true)));
  }

  final _Api _api;

  @override
  pb.ShardClient get api => _api;
}

Future<void> _show(WidgetTester tester, _Api api, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: BlocProvider<CoreCubit>.value(
        value: _Core(api),
        child: const Scaffold(body: SecretsScreen()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void main() {
  for (final size in const [Size(1280, 800), Size(360, 800)]) {
    final at = 'at ${size.width.toInt()} px';

    testWidgets('merges two passwords, asking which value to keep $at', (tester) async {
      final api = _Api();
      await _show(tester, api, size);
      // As listed: Mail, Mail old, Bank, Grafana (after the "all" box).
      await _tap(tester, find.byType(HmCheckbox).at(1));
      await _tap(tester, find.byType(HmCheckbox).at(2));
      await _tap(tester, find.text('Merge'));
      expect(find.text('These fields differ. Which value to keep?'), findsOneWidget);
      // Title and password differ; the login is the same and is not asked.
      expect(find.text('Mail  —  Mail'), findsOneWidget);
      expect(find.text('me  —  Mail'), findsNothing);
      await _tap(tester, find.text('Show secret values'));
      await _tap(tester, find.text('first-pw  —  Mail'));
      await _tap(tester, find.text('second-pw  —  Mail old').last);
      await _tap(tester, find.text('Merge').last);
      final r = api.merged!;
      expect(r.into.id, 'mail');
      expect(r.into.version, 'v1');
      expect(r.into.title, 'Mail');
      expect(r.into.password, 'second-pw');
      expect(r.fromId, 'old');
      expect(r.fromVersion, 'v2');
      expect(r.into.serverSet, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10)); // the toast goes
    });

    testWidgets('shows 2FA codes on accounts $at', (tester) async {
      await _show(tester, _Api(), size);
      expect(find.text('123 456'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('expands a server to its passwords $at', (tester) async {
      await _show(tester, _Api(), size);
      await _tap(tester, find.text('Servers'));
      expect(find.text('PASSWORDS: 1'), findsOneWidget); // badges are upper case
      expect(find.text('Grafana'), findsNothing);
      await _tap(tester, find.bySemanticsLabel('Show passwords (1)'));
      expect(find.text('Grafana'), findsOneWidget);
      await _tap(tester, find.bySemanticsLabel('Hide passwords'));
      expect(find.text('Grafana'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 1));
    });
  }
}
