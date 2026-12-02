import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/desktop/desktop_window.dart';
import '../../core/i18n.dart';
import '../../core/theme/layout.dart';
import '../../core/theme/typography.dart';
import '../../data/rpc/core_client.dart';
import '../../data/rpc/gen/shard.pbgrpc.dart' as pb;
import '../common/hm.dart';
import '../core/core_cubit.dart';
import 'vpn_file.dart';

/// Entries that have a place in the system: ~/.ssh, gpg-agent, NetworkManager, awg-quick. Phones have
/// none, web3 keys neither.
bool canInstallKey(pb.SecretEntry e) =>
    DesktopWindow.supported &&
    (e.kind == pb.SecretKind.SECRET_SSH ||
        e.kind == pb.SecretKind.SECRET_GPG ||
        e.kind == pb.SecretKind.SECRET_VPN && (e.isOpenVpn || e.isAmneziaWg));

/// A file name in ~/.ssh made of the entry's title ("Work key" → work_key).
/// A title without usable letters gives "id_", the key type and the start of its fingerprint.
String sshFileName(pb.SecretEntry e) {
  final name = e.title.trim().replaceAll(RegExp(r'[^A-Za-z0-9._@+-]+'), '_').replaceAll(RegExp(r'^[._-]+|[._]+$'), '').toLowerCase();
  if (name.isNotEmpty) return name.length > 64 ? name.substring(0, 64).replaceAll(RegExp(r'[._]+$'), '') : name;
  final type = e.keyType.replaceFirst('ssh-', '').replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_');
  final print = e.fingerprint.replaceFirst('SHA256:', '').replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
  return 'id_${type}_${print.length > 8 ? print.substring(0, 8) : print}';
}

/// Installs the key on this computer, after asking. The private key goes
/// from the core to the system, not through the app.
Future<void> installKey(BuildContext context, pb.SecretEntry e) {
  final form = GlobalKey<_InstallState>();
  final busy = ValueNotifier(false);
  return showHmModal<void>(
    context,
    title: tr('Install locally', 'Установить локально'),
    size: HmModalSize.sm,
    body: (_) => _Install(key: form, entry: e, busy: busy),
    actions: (ctx) => [
      HmButton(tr('Cancel', 'Отмена'), variant: HmVariant.neutral, expand: Hm.of(ctx).mobile, onPressed: () => Navigator.pop(ctx)),
      ValueListenableBuilder(
        valueListenable: busy,
        builder: (_, loading, _) => HmButton(
          tr('Install', 'Установить'),
          variant: HmVariant.primary,
          icon: Icons.install_desktop,
          loading: loading,
          expand: Hm.of(ctx).mobile,
          onPressed: () async {
            final done = await form.currentState?.install() ?? false;
            if (done && ctx.mounted) Navigator.pop(ctx);
          },
        ),
      ),
    ],
  );
}

class _Install extends StatefulWidget {
  const _Install({super.key, required this.entry, required this.busy});

  final pb.SecretEntry entry;
  final ValueNotifier<bool> busy;

  @override
  State<_Install> createState() => _InstallState();
}

class _InstallState extends State<_Install> {
  late final _name = TextEditingController(
    text: _ssh ? sshFileName(widget.entry) : (_awg ? vpnInterfaceName(widget.entry.title) : (_vpn ? widget.entry.title : '')),
  );
  String? _error;

  bool get _ssh => widget.entry.kind == pb.SecretKind.SECRET_SSH;
  bool get _awg => _vpn && widget.entry.isAmneziaWg;
  bool get _vpn => widget.entry.kind == pb.SecretKind.SECRET_VPN;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<bool> install() async {
    if (widget.busy.value) return false;
    widget.busy.value = true;
    setState(() => _error = null);
    try {
      final r = await context.read<CoreCubit>().api.installKey(pb.InstallKeyRequest(id: widget.entry.id, fileName: _name.text.trim()));
      Toasts.success(
        r.already
            ? tr('Already installed', 'Уже установлен')
            : (_vpn ? tr('VPN installed', 'VPN установлен') : tr('Key installed', 'Ключ установлен')),
        r.where,
      );
      return true;
    } catch (e) {
      if (mounted) setState(() => _error = errorText(e));
      return false;
    } finally {
      widget.busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        _awg
            ? tr(
                'The configuration is written to /etc/amnezia/amneziawg, outside the vault, readable by root only; the system asks for the administrator password. It does not start by itself.',
                'Конфигурация будет записана в /etc/amnezia/amneziawg, вне vault, с доступом только для root; система спросит пароль администратора. Сама она не запускается.',
              )
            : _vpn
            ? tr(
                'A connection is added to NetworkManager for your user; it does not start by itself. Certificates and keys are written to your home folder, outside the vault. NetworkManager asks for passwords when connecting.',
                'В NetworkManager будет добавлено подключение для вашего пользователя; само оно не запускается. Сертификаты и ключи будут записаны в домашнюю папку, вне vault. Пароли NetworkManager спросит при подключении.',
              )
            : _ssh
            ? tr(
                'The private key and its .pub are written to ~/.ssh, outside the vault. Existing files are not replaced.',
                'Приватный ключ и его .pub будут записаны в ~/.ssh, вне vault. Существующие файлы не заменяются.',
              )
            : tr(
                'The key is imported into gpg and gpg-agent of this computer, outside the vault. If it has a passphrase, gpg asks for it on first use.',
                'Ключ будет импортирован в gpg и gpg-agent этого компьютера, вне vault. Если у него есть пароль, gpg спросит его при первом использовании.',
              ),
        style: HmText.body.copyWith(height: 1.5),
      ),
      const SizedBox(height: 12),
      if (_ssh)
        HmTextField(
          label: tr('File name in ~/.ssh', 'Имя файла в ~/.ssh'),
          controller: _name,
          identifier: true,
          error: _error,
          hint: tr(
            'ssh finds id_ed25519, id_ecdsa and id_rsa by itself; other names need -i or IdentityFile',
            'id_ed25519, id_ecdsa и id_rsa ssh находит сам; для других имён нужен -i или IdentityFile',
          ),
        )
      else if (_awg)
        HmTextField(
          label: tr('Interface name', 'Имя интерфейса'),
          controller: _name,
          identifier: true,
          error: _error,
          hint: tr('Up to 15 characters; start with: sudo awg-quick up NAME', 'До 15 символов; запуск: sudo awg-quick up ИМЯ'),
        )
      else if (_vpn)
        HmTextField(
          label: tr('Connection name', 'Имя подключения'),
          controller: _name,
          error: _error,
          hint: tr('A connection with the same name is not replaced', 'Подключение с таким же именем не заменяется'),
        )
      else ...[
        HmField(tr('Fingerprint', 'Отпечаток'), SelectableText(widget.entry.fingerprint)),
        if (_error != null) HmBanner(_error!, tone: HmTone.error),
      ],
    ],
  );
}
