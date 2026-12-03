import 'package:fixnum/fixnum.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart';
import 'package:shard/data/rpc/endpoint.dart';
import 'package:shard/data/rpc/gen/shard.pbgrpc.dart' as pb;
import 'package:shard/presentation/core/core_cubit.dart';
import 'package:shard/presentation/files/transfers.dart';

class _NoLauncher extends Fake implements CoreLauncher {}

class _Reply<T> extends Fake implements ResponseFuture<T> {
  _Reply(T value) : _f = Future.value(value);

  final Future<T> _f;

  @override
  Future<S> then<S>(dynamic Function(T) onValue, {Function? onError}) => _f.then<S>((v) async => await onValue(v) as S, onError: onError);
}

class _Api extends Fake implements pb.ShardClient {
  _Api(this.items);

  List<pb.Transfer> items;
  String? cancelled;
  var cleared = false;

  @override
  ResponseFuture<pb.TransfersReply> transfers(pb.Empty request, {CallOptions? options}) => _Reply(pb.TransfersReply(transfers: items));

  @override
  ResponseFuture<pb.Empty> cancelTransfer(pb.IdRequest request, {CallOptions? options}) {
    cancelled = request.id;
    items = [for (final t in items) t.id == request.id ? (t.deepCopy()..state = pb.Transfer_State.CANCELLED) : t];
    return _Reply(pb.Empty());
  }

  @override
  ResponseFuture<pb.Empty> clearTransfers(pb.Empty request, {CallOptions? options}) {
    cleared = true;
    items = [];
    return _Reply(pb.Empty());
  }
}

class _Core extends CoreCubit {
  _Core(this._api) : super(_NoLauncher()) {
    emit(CoreState(conn: Conn.ready, state: pb.State(unlocked: true, ready: true), transfers: _api.items));
  }

  final _Api _api;

  @override
  pb.ShardClient get api => _api;
}

pb.Transfer _t(String id, pb.Transfer_Kind kind, pb.Transfer_State state, String name, {int done = 0, int total = 0, String error = ''}) =>
    pb.Transfer(id: id, kind: kind, state: state, name: name, path: '/$name', files: 1, doneBytes: Int64(done), totalBytes: Int64(total), error: error);

void main() {
  for (final size in const [Size(1280, 800), Size(360, 800)]) {
    testWidgets('shows the queue and cancels a transfer at ${size.width.toInt()} px', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final api = _Api([
        _t('2', pb.Transfer_Kind.DOWNLOAD, pb.Transfer_State.RUNNING, 'big.iso', done: 40, total: 100),
        _t('1', pb.Transfer_Kind.UPLOAD, pb.Transfer_State.FAILED, 'notes.txt', total: 5, error: 'storage full'),
      ]);
      final core = _Core(api);
      await tester.pumpWidget(
        MaterialApp(
          home: BlocProvider<CoreCubit>.value(
            value: core,
            child: const Scaffold(body: Center(child: TransfersPill())),
          ),
        ),
      );
      expect(find.text('1 · 40%'), findsOneWidget);

      await tester.tap(find.byType(TransfersPill));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('big.iso'), findsOneWidget);
      expect(find.text('DOWNLOADING'), findsOneWidget);
      expect(find.text('40 B of 100 B · 40%'), findsOneWidget);
      expect(find.text('storage full'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.close));
      await tester.pump();
      expect(api.cancelled, '2');
      expect(find.text('CANCELLED'), findsOneWidget);
      expect(find.text('1 FAILED'), findsOneWidget); // the pill behind the modal

      await tester.tap(find.text('Clear finished'));
      await tester.pump();
      expect(api.cleared, isTrue);
      expect(find.text('No uploads or downloads yet.'), findsOneWidget);
      expect(find.byType(TransfersPill), findsOneWidget);
      expect(find.text('1 FAILED'), findsNothing);
      expect(tester.takeException(), isNull);
      await core.close();
    });
  }
}
