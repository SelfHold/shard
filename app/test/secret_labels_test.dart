import 'package:flutter_test/flutter_test.dart';
import 'package:shard/data/rpc/gen/shard.pbgrpc.dart' as pb;
import 'package:shard/presentation/secrets/secret_util.dart';

void main() {
  final labels = SecretLabels([
    pb.SecretLabelKind(key: 'enclave.profile', app: 'enclave', name: 'Enclave profile', values: {'b': 'Work', 'a': 'Home'}.entries),
    pb.SecretLabelKind(key: 'other.thing', app: 'other'),
  ]);

  test('names keys and values, falling back to the raw ones', () {
    expect(labels.describe('enclave.profile', 'b'), 'Enclave profile: Work');
    expect(labels.valueName('enclave.profile', 'zz'), 'zz');
    expect(labels.keyName('other.thing'), 'other.thing');
    expect(labels.keyName('unknown.key'), 'unknown.key');
  });

  test('values are sorted by name', () {
    expect(labels.values('enclave.profile').values, ['Home', 'Work']);
    expect(labels.values('unknown.key'), isEmpty);
  });

  test('keys include those entries carry', () {
    final e = pb.SecretEntry(labels: {'parley.account': 'x'}.entries);
    expect(labels.keys([e]), ['enclave.profile', 'other.thing', 'parley.account']);
  });
}
