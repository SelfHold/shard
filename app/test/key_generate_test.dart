import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart';
import 'package:shard/data/rpc/endpoint.dart';
import 'package:shard/data/rpc/gen/shard.pbgrpc.dart' as pb;
import 'package:shard/presentation/common/hm.dart';
import 'package:shard/presentation/core/core_cubit.dart';
import 'package:shard/presentation/secrets/secret_editor.dart';

class _NoLauncher extends Fake implements CoreLauncher {}

class _Reply<T> extends Fake implements ResponseFuture<T> {
  _Reply(T value) : _f = Future.value(value);

  final Future<T> _f;

  @override
  Future<S> then<S>(dynamic Function(T) onValue, {Function? onError}) => _f.then<S>((v) async => await onValue(v) as S, onError: onError);
}

class _Api extends Fake implements pb.ShardClient {
  pb.SecretEntry? put;

  @override
  ResponseFuture<pb.SecretEntry> putSecret(pb.SecretEntry request, {CallOptions? options}) {
    put = request.deepCopy(); // the editor clears its request
    return _Reply(pb.SecretEntry(id: 'x', title: request.title));
  }
}

class _Core extends CoreCubit {
  _Core(this._api) : super(_NoLauncher());

  final _Api _api;

  @override
  pb.ShardClient get api => _api;
}

Finder _field(String label) =>
    find.descendant(of: find.byWidgetPredicate((w) => w is HmTextField && w.label == label), matching: find.byType(EditableText));

void main() {
  for (final width in const [1280.0, 360.0]) {
    Future<_Api> open(WidgetTester tester, pb.SecretKind kind) async {
      tester.view.physicalSize = Size(width, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final api = _Api();
      await tester.pumpWidget(
        BlocProvider<CoreCubit>.value(
          value: _Core(api),
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => TextButton(
                  onPressed: () => showSecretEditor(ctx, groups: const [], kinds: [kind]),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Generate'));
      await tester.pumpAndSettle();
      await tester.enterText(_field('Title'), 'my key');
      return api;
    }

    Future<void> save(WidgetTester tester) async {
      await tester.tap(find.text('Save'));
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
    }

    testWidgets('generates an SSH key at ${width.toInt()} px', (tester) async {
      final api = await open(tester, pb.SecretKind.SECRET_SSH);
      expect(_field('Private key'), findsNothing);
      await tester.enterText(_field('Passphrase'), 'pw');
      await save(tester);
      expect(api.put, isNull, reason: 'the passphrases differ');
      await tester.enterText(_field('Repeat the passphrase'), 'pw');
      await save(tester);
      expect(api.put!.generate.algorithm, pb.KeyAlgorithm.KEY_ED25519);
      expect(api.put!.passphrase, 'pw');
      expect(api.put!.privateKey, isEmpty);
      await tester.pump(const Duration(seconds: 30));
    });

    testWidgets('generates a GPG key at ${width.toInt()} px', (tester) async {
      final api = await open(tester, pb.SecretKind.SECRET_GPG);
      await save(tester);
      expect(api.put, isNull, reason: 'no user id');
      await tester.enterText(_field('Name'), 'Ann');
      await save(tester);
      expect(api.put!.generate.name, 'Ann');
      await tester.pump(const Duration(seconds: 30));
    });

    testWidgets('generates a web3 key at ${width.toInt()} px', (tester) async {
      final api = await open(tester, pb.SecretKind.SECRET_WEB3);
      await save(tester);
      expect(api.put!.hasGenerate(), isTrue);
      expect(api.put!.network, pb.Web3Network.WEB3_EVM);
      await tester.pump(const Duration(seconds: 30));
    });
  }
}
