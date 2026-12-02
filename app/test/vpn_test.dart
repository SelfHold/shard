import 'package:fixnum/fixnum.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart';
import 'package:shard/data/rpc/endpoint.dart';
import 'package:shard/data/rpc/gen/shard.pbgrpc.dart' as pb;
import 'package:shard/presentation/core/core_cubit.dart';
import 'package:shard/presentation/secrets/secrets_screen.dart';

class _NoLauncher extends Fake implements CoreLauncher {}

class _Reply<T> extends Fake implements ResponseFuture<T> {
  _Reply(T value) : _f = Future.value(value);

  final Future<T> _f;

  @override
  Future<S> then<S>(dynamic Function(T) onValue, {Function? onError}) => _f.then<S>((v) async => await onValue(v) as S, onError: onError);

  @override
  Future<T> whenComplete(dynamic Function() action) => _f.whenComplete(() => action());
}

class _Api extends Fake implements pb.ShardClient {
  _Api({this.subscription = false});

  final bool subscription;
  pb.SecretEntry? put;

  @override
  ResponseFuture<pb.SecretEntry> getSecret(pb.IdRequest request, {CallOptions? options}) =>
      _Reply(pb.SecretEntry(id: request.id, config: 'vpn://KEY\n', keyType: 'amnezia-api', opened: true));
  pb.InstallKeyRequest? installed;

  @override
  ResponseFuture<pb.SecretsReply> listSecrets(pb.Empty request, {CallOptions? options}) => _Reply(
    pb.SecretsReply(
      entries: [
        pb.SecretEntry(id: 'p', title: 'login', kind: pb.SecretKind.SECRET_PASSWORD, updatedUnix: Int64(1)),
        pb.SecretEntry(
          id: 'v',
          title: 'office',
          kind: pb.SecretKind.SECRET_VPN,
          url: subscription ? '' : 'vpn.example.com:1194',
          comment: subscription ? 'amnezia-premium · de' : '',
          keyType: subscription ? 'amnezia-api' : 'openvpn',
          updatedUnix: Int64(1),
        ),
      ],
    ),
  );

  @override
  ResponseFuture<pb.DerivedKey> deriveKey(pb.DeriveKeyRequest request, {CallOptions? options}) =>
      _Reply(pb.DerivedKey(keyType: 'openvpn', address: 'h:${request.config.length}'));

  @override
  ResponseFuture<pb.SecretEntry> putSecret(pb.SecretEntry request, {CallOptions? options}) {
    put = request.deepCopy(); // the editor clears it
    return _Reply(pb.SecretEntry(id: 'n', title: request.title));
  }

  @override
  ResponseFuture<pb.InstallKeyReply> installKey(pb.InstallKeyRequest request, {CallOptions? options}) {
    installed = request;
    return _Reply(pb.InstallKeyReply(where: 'NetworkManager: ${request.fileName}'));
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

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void main() {
  for (final size in const [Size(1280, 800), Size(360, 800)]) {
    testWidgets('the VPN tab adds and installs at ${size.width.toInt()} px', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final api = _Api();
      await tester.pumpWidget(
        BlocProvider<CoreCubit>.value(
          value: _Core(api),
          child: const MaterialApp(home: Scaffold(body: SecretsScreen())),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('office'), findsNothing);
      await _tap(tester, find.text('VPN'));
      expect(find.text('office'), findsOneWidget);
      expect(find.text('login'), findsNothing);
      expect(find.text('vpn.example.com:1194'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _tap(tester, find.text('Add'));
      Finder field(String label) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == label);
      await tester.enterText(find.byType(TextField).hitTestable().first, 'Home');
      await tester.ensureVisible(field('client\nremote vpn.example.com 1194'));
      await tester.enterText(field('client\nremote vpn.example.com 1194'), 'remote h 5');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.text('h:10'), findsOneWidget);
      await _tap(tester, find.text('Save'));
      expect((api.put!.kind, api.put!.config, api.put!.title), (pb.SecretKind.SECRET_VPN, 'remote h 5', 'Home'));
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10));
    });
  }

  for (final size in const [Size(1280, 800), Size(360, 800)]) {
    testWidgets('a subscription is copied, not installed, at ${size.width.toInt()} px', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
        if (c.method == 'Clipboard.setData') copied = (c.arguments as Map)['text'] as String;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await tester.pumpWidget(
        BlocProvider<CoreCubit>.value(
          value: _Core(_Api(subscription: true)),
          child: const MaterialApp(home: Scaffold(body: SecretsScreen())),
        ),
      );
      await tester.pumpAndSettle();
      await _tap(tester, find.text('VPN'));
      expect(find.text('amnezia-premium · de'), findsOneWidget);
      expect(find.text('SUBSCRIPTION'), findsOneWidget);
      expect(find.byIcon(Icons.install_desktop), findsNothing);
      await _tap(tester, find.byIcon(Icons.copy_outlined));
      expect(copied, 'vpn://KEY');
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 40));
      await tester.pumpAndSettle();
      await _tap(tester, find.text('office'));
      expect(find.textContaining('holds no tunnel'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('installs under the entry title', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = _Api();
    await tester.pumpWidget(
      BlocProvider<CoreCubit>.value(
        value: _Core(api),
        child: const MaterialApp(home: Scaffold(body: SecretsScreen())),
      ),
    );
    await tester.pumpAndSettle();
    await _tap(tester, find.text('VPN'));
    await _tap(tester, find.byIcon(Icons.install_desktop));
    await _tap(tester, find.text('Install'));
    expect((api.installed!.id, api.installed!.fileName), ('v', 'office'));
    await tester.pump(const Duration(seconds: 10));
  });
}
