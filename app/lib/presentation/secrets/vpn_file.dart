import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';

import '../../core/i18n.dart';
import '../../data/rpc/core_client.dart';
import '../../data/rpc/gen/shard.pbgrpc.dart' as pb;
import '../common/hm.dart';

/// The core reads a configuration of at most this size.
const maxVpnConfig = 64 << 10;

/// What a VPN entry is, by its keyType.
extension VpnText on pb.SecretEntry {
  /// A vpn:// key of AmneziaVPN.
  bool get isVpnKey => keyType.startsWith('amnezia-') || keyType == 'amnezia';

  /// A subscription: AmneziaVPN asks its gateway for the tunnel.
  bool get isVpnSubscription => keyType == 'amnezia-api';

  /// Goes into NetworkManager.
  bool get isOpenVpn => keyType == 'openvpn' || keyType == 'amnezia-openvpn';

  /// Goes to awg-quick.
  bool get isAmneziaWg => keyType == 'amneziawg' || keyType == 'amnezia-awg';

  /// Short, for the list.
  String get vpnBadge => isVpnSubscription
      ? tr('Subscription', 'Подписка')
      : isVpnKey
      ? 'Amnezia'
      : vpnType;

  String get vpnType => vpnTypeLabel(keyType);

  /// Address; for a subscription, what it is.
  String get vpnSubtitle => url.isNotEmpty ? url : comment;
}

String vpnTypeLabel(String keyType) => switch (keyType) {
  'openvpn' => 'OpenVPN',
  'wireguard' => 'WireGuard',
  'amneziawg' => 'AmneziaWG',
  'amnezia-openvpn' => 'Amnezia · OpenVPN',
  'amnezia-awg' => 'Amnezia · AWG',
  'amnezia-api' => tr('Amnezia subscription', 'Подписка Amnezia'),
  'amnezia' => 'Amnezia',
  _ => 'VPN',
};

/// The extension programs expect: AmneziaVPN keys are kept in .vpn files.
String vpnExtension(String keyType) => switch (keyType) {
  'openvpn' => 'ovpn',
  'wireguard' || 'amneziawg' => 'conf',
  _ => 'vpn',
};

/// A network interface name (at most 15 characters) made of the title.
String vpnInterfaceName(String title) {
  final name = title.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]+'), '-').replaceAll(RegExp(r'^-+'), '');
  final cut = (name.length > 15 ? name.substring(0, 15) : name).replaceAll(RegExp(r'-+$'), '');
  return cut.isEmpty ? 'awg0' : cut;
}

/// A file name made of the entry's title ("Work / EU" → "Work _ EU.ovpn").
String vpnFileName(String title, [String extension = 'ovpn']) {
  final name = title.replaceAll(RegExp(r'[\x00-\x1f/\\:*?"<>|]+'), '_').replaceAll(RegExp(r'^[ .]+|[ .]+$'), '');
  return '${name.isEmpty ? 'vpn' : String.fromCharCodes(name.runes.take(60))}.$extension';
}

/// Writes the configuration where the user chooses, for another computer
/// or a phone's VPN app. The file is not encrypted.
Future<void> saveVpnFile(String title, String keyType, String config) async {
  try {
    final bytes = utf8.encode(config);
    final path = await FilePicker.platform.saveFile(
      dialogTitle: tr('Save configuration', 'Сохранить конфигурацию'),
      fileName: vpnFileName(title, vpnExtension(keyType)),
      bytes: bytes,
    );
    if (path == null) return;
    if (!Platform.isAndroid) {
      final f = File(path);
      await f.writeAsBytes(const [], flush: true);
      // Private before the keys are in it.
      if (Platform.isLinux || Platform.isMacOS) await Process.run('chmod', ['600', path]);
      await f.writeAsBytes(bytes, flush: true);
    }
    Toasts.success(tr('Configuration saved', 'Конфигурация сохранена'), tr('The file is not encrypted', 'Файл не зашифрован'));
  } catch (e) {
    Toasts.error(tr('Could not save', 'Не удалось сохранить'), errorText(e));
  }
}
