import 'package:flutter_test/flutter_test.dart';
import 'package:shard/data/rpc/gen/shard.pbgrpc.dart' as pb;
import 'package:shard/presentation/secrets/key_install.dart';
import 'package:shard/presentation/secrets/secret_util.dart';
import 'package:shard/presentation/secrets/vpn_file.dart';

void main() {
  test('every kind has its tab', () {
    expect(SafeTab.of(pb.SecretKind.SECRET_PASSWORD), SafeTab.passwords);
    expect(SafeTab.of(pb.SecretKind.SECRET_KIND_UNSPECIFIED), SafeTab.passwords);
    for (final k in [pb.SecretKind.SECRET_SSH, pb.SecretKind.SECRET_GPG, pb.SecretKind.SECRET_WEB3]) {
      expect(SafeTab.of(k), SafeTab.keys);
    }
    expect(SafeTab.of(pb.SecretKind.SECRET_SERVER), SafeTab.servers);
    expect(SafeTab.of(pb.SecretKind.SECRET_TOTP), SafeTab.totp);
    expect(SafeTab.of(pb.SecretKind.SECRET_VPN), SafeTab.vpn);
  });

  test('SSH file names', () {
    String name(String title) => sshFileName(pb.SecretEntry(title: title, keyType: 'ssh-ed25519', fingerprint: 'SHA256:ab/cd+efghij'));
    expect(name('id_ed25519'), 'id_ed25519');
    expect(name(' Work key (prod) '), 'work_key_prod');
    expect(name('../../etc/passwd'), 'etc_passwd');
    expect(name('Рабочий'), 'id_ed25519_abcdefgh');
  });

  test('VPN file names', () {
    expect(vpnFileName('Work / EU'), 'Work _ EU.ovpn');
    expect(vpnFileName('../x'), '_x.ovpn');
    expect(vpnFileName(' . '), 'vpn.ovpn');
    expect(vpnFileName('Работа'), 'Работа.ovpn');
    expect(vpnFileName('Key', vpnExtension('amnezia-api')), 'Key.vpn');
    expect(vpnFileName('Key', vpnExtension('amneziawg')), 'Key.conf');
  });

  test('VPN interface names', () {
    expect(vpnInterfaceName('Home VPN (NL)'), 'home-vpn-nl');
    expect(vpnInterfaceName('A very long title'), 'a-very-long-tit');
    expect(vpnInterfaceName('Дом'), 'awg0');
  });

  test('only keys with a place in the system can be installed', () {
    expect(canInstallKey(pb.SecretEntry(kind: pb.SecretKind.SECRET_SSH)), isTrue);
    expect(canInstallKey(pb.SecretEntry(kind: pb.SecretKind.SECRET_GPG)), isTrue);
    bool vpn(String type) => canInstallKey(pb.SecretEntry(kind: pb.SecretKind.SECRET_VPN, keyType: type));
    for (final t in ['openvpn', 'amneziawg', 'amnezia-openvpn', 'amnezia-awg']) {
      expect(vpn(t), isTrue, reason: t);
    }
    for (final t in ['wireguard', 'amnezia', 'amnezia-api', '']) {
      expect(vpn(t), isFalse, reason: t);
    }
    expect(canInstallKey(pb.SecretEntry(kind: pb.SecretKind.SECRET_WEB3)), isFalse);
  });
}
