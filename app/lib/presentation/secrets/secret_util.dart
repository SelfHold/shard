import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import '../../core/i18n.dart';
import '../../data/rpc/gen/shard.pbgrpc.dart' as pb;
import '../common/hm.dart';

/// Copies a secret and clears the clipboard after [clearAfter], unless
/// something else was copied meanwhile.
class SecretClipboard {
  SecretClipboard._();

  static const clearAfter = Duration(seconds: 30);
  static Timer? _timer;

  static Future<void> copy(String value, String what) async {
    await Clipboard.setData(ClipboardData(text: value));
    _timer?.cancel();
    _timer = Timer(clearAfter, () async {
      final now = await Clipboard.getData(Clipboard.kTextPlain);
      if (now?.text == value) await Clipboard.setData(const ClipboardData(text: ''));
    });
    Toasts.success(tr('$what copied', '$what: скопировано'), tr('The clipboard is cleared in 30 s', 'Буфер обмена очистится через 30 с'));
  }

  /// Copies a value that is not secret (public key, address, login).
  static Future<void> copyPlain(String value, String what) async {
    await Clipboard.setData(ClipboardData(text: value));
    Toasts.success(tr('$what copied', '$what: скопировано'));
  }
}

/// A random password: letters, digits and symbols, at least one of each.
String generatePassword({int length = 20}) {
  const lower = 'abcdefghijkmnopqrstuvwxyz';
  const upper = 'ABCDEFGHJKLMNPQRSTUVWXYZ';
  const digits = '23456789';
  const symbols = r'!#$%&*+-=?@^_~';
  const all = lower + upper + digits + symbols;
  final r = Random.secure();
  String pick(String set) => set[r.nextInt(set.length)];
  final chars = [pick(lower), pick(upper), pick(digits), pick(symbols), for (var i = 4; i < length; i++) pick(all)];
  chars.shuffle(r);
  return chars.join();
}

/// The largest picture the core accepts for a group.
const maxIconBytes = 64 << 10;

/// Scales a picture down to a square PNG that fits [maxIconBytes].
Future<Uint8List> groupIcon(Uint8List source) async {
  for (final side in const [128, 96, 64, 48]) {
    final codec = await ui.instantiateImageCodec(source);
    final frame = await codec.getNextFrame();
    final img = frame.image;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    // Centre crop to a square, then scale.
    final s = min(img.width, img.height).toDouble();
    final src = ui.Rect.fromLTWH((img.width - s) / 2, (img.height - s) / 2, s, s);
    final dst = ui.Rect.fromLTWH(0, 0, side.toDouble(), side.toDouble());
    canvas.drawImageRect(img, src, dst, ui.Paint()..filterQuality = ui.FilterQuality.high);
    final out = await recorder.endRecording().toImage(side, side);
    final png = await out.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    out.dispose();
    codec.dispose();
    if (png != null && png.lengthInBytes <= maxIconBytes) return png.buffer.asUint8List();
  }
  throw tr('The picture is too detailed to fit 64 KiB', 'Картинка не помещается в 64 КиБ');
}

extension SecretKindText on pb.SecretKind {
  String get label => switch (this) {
    pb.SecretKind.SECRET_SSH => tr('SSH key', 'SSH-ключ'),
    pb.SecretKind.SECRET_GPG => tr('GPG key', 'GPG-ключ'),
    pb.SecretKind.SECRET_WEB3 => tr('Web3 key', 'Web3-ключ'),
    pb.SecretKind.SECRET_TOTP => tr('2FA code', '2FA-код'),
    pb.SecretKind.SECRET_SERVER => tr('Server', 'Сервер'),
    pb.SecretKind.SECRET_VPN => 'VPN',
    _ => tr('Password', 'Пароль'),
  };
}

/// The lists of the safe, one per tab.
enum SafeTab {
  passwords([pb.SecretKind.SECRET_PASSWORD]),
  keys([pb.SecretKind.SECRET_SSH, pb.SecretKind.SECRET_GPG, pb.SecretKind.SECRET_WEB3]),
  servers([pb.SecretKind.SECRET_SERVER]),
  vpn([pb.SecretKind.SECRET_VPN]),
  totp([pb.SecretKind.SECRET_TOTP]);

  const SafeTab(this.kinds);

  /// Kinds a new entry of the tab may have.
  final List<pb.SecretKind> kinds;

  String get label => switch (this) {
    passwords => tr('Passwords', 'Пароли'),
    keys => tr('Keys', 'Ключи'),
    servers => tr('Servers', 'Серверы'),
    vpn => 'VPN',
    totp => tr('2FA codes', '2FA-коды'),
  };

  /// The tab that lists [kind]; a kind this version does not know is
  /// listed with the passwords, so that no entry is hidden.
  static SafeTab of(pb.SecretKind kind) => values.where((t) => t.kinds.contains(kind)).firstOrNull ?? passwords;
}

extension Web3NetworkText on pb.Web3Network {
  String get label => switch (this) {
    pb.Web3Network.WEB3_SOLANA => 'Solana',
    _ => 'Ethereum / EVM',
  };
}

/// "user@host:port" of a server entry (url is host[:port]).
String sshTarget(pb.SecretEntry e) => e.username.isEmpty ? e.url : '${e.username}@${e.url}';

/// Labels connected apps put on logins ("enclave.profile" → "a1b2c3d4"),
/// with the names the apps gave them (their record "shard.labels").
class SecretLabels {
  SecretLabels(Iterable<pb.SecretLabelKind> kinds) : _byKey = {for (final k in kinds) k.key: k};

  static final empty = SecretLabels(const []);

  final Map<String, pb.SecretLabelKind> _byKey;

  /// "Enclave profile", or the key when its app gave no name.
  String keyName(String key) {
    final name = _byKey[key]?.name ?? '';
    return name.isEmpty ? key : name;
  }

  /// "Work", or the value itself when its app did not name it.
  String valueName(String key, String value) {
    final name = _byKey[key]?.values[value] ?? '';
    return name.isEmpty ? value : name;
  }

  /// The values an app named for [key], by name.
  Map<String, String> values(String key) {
    final out = {for (final v in (_byKey[key]?.values ?? const <String, String>{}).entries) v.key: v.value};
    return Map.fromEntries(out.entries.toList()..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase())));
  }

  /// Label keys to offer: the named ones and those [entries] carry.
  List<String> keys([Iterable<pb.SecretEntry> entries = const []]) =>
      {..._byKey.keys, for (final e in entries) ...e.labels.keys}.toList()..sort();

  /// "Enclave profile: Work".
  String describe(String key, String value) => '${keyName(key)}: ${valueName(key, value)}';
}
