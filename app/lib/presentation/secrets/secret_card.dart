import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/format.dart';
import '../../core/i18n.dart';
import '../../core/theme/colors.dart';
import '../../core/theme/layout.dart';
import '../../core/theme/typography.dart';
import '../../data/rpc/core_client.dart';
import '../../data/rpc/gen/shard.pbgrpc.dart' as pb;
import '../common/hm.dart';
import '../core/core_cubit.dart';
import 'key_install.dart';
import 'secret_editor.dart';
import 'secret_util.dart';
import 'totp.dart';
import 'vpn_file.dart';

/// Shows one entry. Its secret fields are asked from the core when the card
/// opens and dropped when it closes: they live only in memory, only while
/// the card is on screen.
/// With [readOnly] (no storage: the safe is this device's copy) nothing
/// can be changed. [entries] (the safe's list, without secrets) name the
/// keys and servers an entry refers to.
Future<void> showSecretCard(
  BuildContext context, {
  required pb.SecretEntry entry,
  required List<pb.SecretGroup> groups,
  List<pb.SecretEntry> entries = const [],
  SecretLabels? labels,
  bool readOnly = false,
}) {
  final card = GlobalKey<_SecretCardState>();
  final names = labels ?? SecretLabels.empty;
  return showHmModal<void>(
    context,
    title: entry.title,
    size: HmModalSize.lg,
    body: (_) => _SecretCard(
      key: card,
      entry: entry,
      groups: groups,
      entries: entries,
      labels: names,
      readOnly: readOnly,
    ),
    actions: (ctx) => [
      HmButton(
        tr('Close', 'Закрыть'),
        variant: HmVariant.neutral,
        expand: Hm.of(ctx).mobile,
        onPressed: () => Navigator.pop(ctx),
      ),
      if (canInstallKey(entry))
        HmButton(
          tr('Install locally', 'Установить локально'),
          icon: Icons.install_desktop,
          expand: Hm.of(ctx).mobile,
          onPressed: () => installKey(ctx, entry),
        ),
      if (entry.kind == pb.SecretKind.SECRET_VPN)
        HmButton(
          tr('Save file', 'Сохранить файл'),
          icon: Icons.save_alt,
          expand: Hm.of(ctx).mobile,
          onPressed: () async {
            final opened = card.currentState?._opened;
            if (opened != null)
              await saveVpnFile(entry.title, opened.keyType, opened.config);
          },
        ),
      if (!readOnly)
        HmButton(
          tr('Edit', 'Изменить'),
          variant: HmVariant.primary,
          icon: Icons.edit_outlined,
          expand: Hm.of(ctx).mobile,
          onPressed: () async {
            final opened = card.currentState?._opened;
            if (opened == null) return;
            // The editor gets its own copy; the card closes either way.
            final copy = opened.deepCopy();
            Navigator.pop(ctx);
            await showSecretEditor(
              context,
              groups: groups,
              entries: entries,
              labels: names,
              entry: copy,
            );
            copy.clear();
          },
        ),
    ],
  );
}

class _SecretCard extends StatefulWidget {
  const _SecretCard({
    super.key,
    required this.entry,
    required this.groups,
    required this.entries,
    required this.labels,
    this.readOnly = false,
  });

  final pb.SecretEntry entry;
  final List<pb.SecretGroup> groups;
  final List<pb.SecretEntry> entries;
  final SecretLabels labels;
  final bool readOnly;

  @override
  State<_SecretCard> createState() => _SecretCardState();
}

class _SecretCardState extends State<_SecretCard> {
  pb.SecretEntry? _opened;
  String? _error;
  TotpCodes? _codes;
  bool _showRecovery = false;

  late final CoreCubit _core;

  bool get _isTotp => widget.entry.kind == pb.SecretKind.SECRET_TOTP;

  /// A 2FA entry, or an account: a password with its 2FA codes.
  bool get _hasTotp => _isTotp || widget.entry.hasTotp;

  @override
  void initState() {
    super.initState();
    _core = context.read<CoreCubit>();
    if (_hasTotp) _codes = TotpCodes(_core.api);
    _open();
  }

  void _open() {
    _core.api.getSecret(pb.IdRequest(id: widget.entry.id)).then(
      (e) {
        if (mounted) {
          setState(() {
            _opened?.clear();
            _opened = e;
          });
        } else {
          e.clear();
        }
      },
      onError: (Object e) =>
          mounted ? setState(() => _error = errorText(e)) : null,
    );
  }

  @override
  void dispose() {
    _opened?.clear(); // drop the plaintext with the card
    _opened = null;
    _codes?.dispose();
    super.dispose();
  }

  void _toggleRecovery() => setState(() => _showRecovery = !_showRecovery);

  /// Removes a recovery code once it was used to log in.
  Future<void> _useCode(String code) async {
    final ok = await confirm(
      context,
      title: tr('Remove the used code?', 'Удалить использованный код?'),
      message: tr(
        '“$code” will be removed on all devices. A recovery code works only once.',
        '«$code» будет удалён на всех устройствах. Код восстановления действует один раз.',
      ),
      action: tr('Remove', 'Удалить'),
      destructive: true,
    );
    if (!ok) return;
    try {
      final saved = await _core.api.useRecoveryCode(
        pb.RecoveryCodeRequest(id: widget.entry.id, code: code),
      );
      Toasts.success(
        tr('Code removed', 'Код удалён'),
        tr('${saved.recoveryLeft} left', 'Осталось: ${saved.recoveryLeft}'),
      );
      if (mounted) _open();
    } catch (e) {
      Toasts.error(tr('Could not remove', 'Не удалось удалить'), errorText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final meta = widget.entry;
    final e = _opened;
    final group = widget.groups.where((g) => g.id == meta.groupId).firstOrNull;
    final devices = {
      for (final d
          in context.read<CoreCubit>().state.status?.devices ?? <pb.Device>[])
        d.id: d.name,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (meta.conflictOf.isNotEmpty) ...[
          HmBanner(
            tr(
              'Conflict copy: this entry was changed on two devices at the same time. Keep the right one, delete the other.',
              'Конфликтная копия: запись изменили на двух устройствах одновременно. Оставьте нужную, другую удалите.',
            ),
            tone: HmTone.warning,
          ),
          const SizedBox(height: 12),
        ],
        HmField(
          tr('Type', 'Тип'),
          Text(
            meta.kind == pb.SecretKind.SECRET_WEB3
                ? '${meta.kind.label} · ${meta.network.label}'
                : meta.kind.label,
          ),
        ),
        if (group != null) HmField(tr('Group', 'Группа'), Text(group.name)),
        if (meta.labels.isNotEmpty)
          HmField(
            tr('Labels', 'Метки'),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final key in meta.labels.keys.toList()..sort())
                  HmPill(
                    child: Text(widget.labels.describe(key, meta.labels[key]!)),
                  ),
              ],
            ),
          ),
        if (meta.username.isNotEmpty)
          HmField(
            _isTotp ? tr('Account', 'Аккаунт') : tr('Login', 'Логин'),
            _Copyable(
              meta.username,
              onCopy: () => SecretClipboard.copyPlain(
                meta.username,
                tr('Login', 'Логин'),
              ),
            ),
          ),
        if (meta.kind == pb.SecretKind.SECRET_VPN) ...[
          HmField(tr('Protocol', 'Протокол'), Text(meta.vpnType)),
          if (meta.comment.isNotEmpty)
            HmField(tr('About', 'О ключе'), SelectableText(meta.comment)),
          if (meta.isVpnKey && !meta.isOpenVpn && !meta.isAmneziaWg) ...[
            HmBanner(
              meta.isVpnSubscription
                  ? tr(
                      'A subscription key holds no tunnel: AmneziaVPN gets it from its service. Copy the key and add it there.',
                      'В ключе подписки нет туннеля: его выдаёт приложению AmneziaVPN его сервис. Скопируйте ключ и добавьте его там.',
                    )
                  : tr(
                      'Only AmneziaVPN can use this key. Copy it and add it there.',
                      'Этот ключ работает только в AmneziaVPN. Скопируйте его и добавьте там.',
                    ),
              tone: HmTone.info,
            ),
            const SizedBox(height: 12),
          ],
          if (meta.url.isNotEmpty)
            HmField(
              tr('Address', 'Адрес'),
              _Copyable(
                meta.url,
                onCopy: () =>
                    SecretClipboard.copyPlain(meta.url, tr('Address', 'Адрес')),
              ),
            ),
        ],
        if (meta.url.isNotEmpty &&
            meta.kind != pb.SecretKind.SECRET_SERVER &&
            meta.kind != pb.SecretKind.SECRET_VPN)
          HmField('URL', _Link(meta.url)),
        if (meta.serverId.isNotEmpty)
          HmField(tr('Server', 'Сервер'), Text(_titleOf(meta.serverId))),
        if (meta.kind == pb.SecretKind.SECRET_SERVER) ...[
          ..._serverFields(meta),
          HmField(tr('Passwords on it', 'Пароли на нём'), _linked(meta)),
        ],
        if (meta.kind == pb.SecretKind.SECRET_SSH ||
            meta.kind == pb.SecretKind.SECRET_GPG) ...[
          if (meta.kind == pb.SecretKind.SECRET_GPG && meta.comment.isNotEmpty)
            HmField(tr('User ID', 'Владелец'), SelectableText(meta.comment)),
          HmField(tr('Key type', 'Тип ключа'), Text(meta.keyType)),
          HmField(
            tr('Fingerprint', 'Отпечаток'),
            _Copyable(
              meta.fingerprint,
              onCopy: () => SecretClipboard.copyPlain(
                meta.fingerprint,
                tr('Fingerprint', 'Отпечаток'),
              ),
            ),
          ),
          HmField(
            tr('Public key', 'Публичный ключ'),
            _Copyable(
              meta.publicKey,
              onCopy: () => SecretClipboard.copyPlain(
                meta.publicKey,
                tr('Public key', 'Публичный ключ'),
              ),
            ),
          ),
          if (meta.kind == pb.SecretKind.SECRET_SSH)
            HmField(tr('Used by servers', 'Используют серверы'), _usedBy(meta)),
        ],
        if (meta.kind == pb.SecretKind.SECRET_WEB3) ...[
          HmField(
            tr('Address', 'Адрес'),
            _Copyable(
              meta.address,
              onCopy: () => SecretClipboard.copyPlain(
                meta.address,
                tr('Address', 'Адрес'),
              ),
            ),
          ),
          if (meta.publicKey.isNotEmpty && meta.publicKey != meta.address)
            HmField(
              tr('Public key', 'Публичный ключ'),
              _Copyable(
                meta.publicKey,
                onCopy: () => SecretClipboard.copyPlain(
                  meta.publicKey,
                  tr('Public key', 'Публичный ключ'),
                ),
              ),
            ),
        ],
        const SizedBox(height: 8),
        if (e == null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: _error != null
                ? HmBanner(_error!, tone: HmTone.error)
                : Row(
                    children: [
                      const SizedBox.square(dimension: 14, child: HmSpinner()),
                      const SizedBox(width: 10),
                      Text(
                        tr('Decrypting…', 'Расшифровка…'),
                        style: HmText.small,
                      ),
                    ],
                  ),
          )
        else ...[
          if (meta.kind == pb.SecretKind.SECRET_PASSWORD ||
              ((meta.kind == pb.SecretKind.SECRET_SERVER ||
                      meta.kind == pb.SecretKind.SECRET_VPN) &&
                  e.password.isNotEmpty))
            HmField(
              tr('Password', 'Пароль'),
              _Secret(e.password, what: tr('Password', 'Пароль')),
            ),
          if (e.server.extraKeys.isNotEmpty)
            HmField(
              tr('Kept by apps', 'Хранят приложения'),
              Text(e.server.extraKeys.join(', '), style: HmText.small),
            ),
          if (_hasTotp) ...[
            HmField(
              _isTotp ? tr('Code', 'Код') : tr('2FA code', '2FA-код'),
              TotpCodeView(codes: _codes!, id: meta.id, large: true),
            ),
            HmField(
              tr('Parameters', 'Параметры'),
              Text(
                '${e.totpAlgorithm} · ${e.totpDigits} · ${tr('${e.totpPeriod} s', '${e.totpPeriod} с')}',
              ),
            ),
            HmField(
              tr('Secret key', 'Секретный ключ'),
              _Secret(e.totpSecret, what: tr('Secret key', 'Секретный ключ')),
            ),
            HmField(
              tr('Recovery codes', 'Коды восстановления'),
              _recoveryCodes(e),
            ),
          ],
          if (meta.kind == pb.SecretKind.SECRET_SSH ||
              meta.kind == pb.SecretKind.SECRET_GPG ||
              meta.kind == pb.SecretKind.SECRET_WEB3)
            HmField(
              tr('Private key', 'Приватный ключ'),
              _Secret(
                e.privateKey,
                what: tr('Private key', 'Приватный ключ'),
                block: meta.kind != pb.SecretKind.SECRET_WEB3,
              ),
            ),
          if (meta.kind == pb.SecretKind.SECRET_VPN)
            HmField(
              meta.isVpnKey
                  ? tr('Key', 'Ключ')
                  : tr('Configuration', 'Конфигурация'),
              _Secret(
                meta.isVpnKey ? e.config.trim() : e.config,
                what: meta.isVpnKey
                    ? tr('Key', 'Ключ')
                    : tr('Configuration', 'Конфигурация'),
                block: true,
              ),
            ),
          if (e.passphrase.isNotEmpty)
            HmField(
              tr('Passphrase', 'Пароль ключа'),
              _Secret(e.passphrase, what: tr('Passphrase', 'Пароль ключа')),
            ),
          if (e.notes.isNotEmpty)
            HmField(tr('Notes', 'Описание'), SelectableText(e.notes)),
        ],
        HmField(
          tr('Changed', 'Изменена'),
          Text(
            '${formatTime(meta.updatedUnix)} · ${devices[meta.device] ?? meta.device}',
          ),
        ),
        if (meta.createdUnix != meta.updatedUnix)
          HmField(tr('Created', 'Создана'), Text(formatTime(meta.createdUnix))),
      ],
    );
  }
}

extension on _SecretCardState {
  String _titleOf(String id) =>
      widget.entries.where((x) => x.id == id).firstOrNull?.title ??
      tr('(missing: $id)', '(нет: $id)');

  List<Widget> _serverFields(pb.SecretEntry meta) {
    final sv = meta.server;
    final target = sshTarget(meta);
    return [
      HmField(
        tr('Host', 'Хост'),
        _Copyable(
          target,
          onCopy: () =>
              SecretClipboard.copyPlain(target, tr('Address', 'Адрес')),
        ),
      ),
      if (sv.protocol == pb.ServerProtocol.SERVER_PROTOCOL_RDP)
        HmField(tr('Protocol', 'Протокол'), const Text('RDP')),
      if (sv.folder.isNotEmpty) HmField(tr('Folder', 'Папка'), Text(sv.folder)),
      HmField(
        tr('Log in with', 'Вход'),
        Text(switch (sv.auth) {
          _ when sv.protocol == pb.ServerProtocol.SERVER_PROTOCOL_RDP => tr(
            'Password',
            'Пароль',
          ),
          pb.ServerAuth.SERVER_AUTH_SSH_KEY =>
            '${tr('SSH key', 'SSH-ключ')} · ${sv.sshKeyId.isEmpty ? '—' : _titleOf(sv.sshKeyId)}',
          pb.ServerAuth.SERVER_AUTH_AGENT => tr(
            'ssh-agent of the device',
            'ssh-agent устройства',
          ),
          pb.ServerAuth.SERVER_AUTH_PASSWORD => tr('Password', 'Пароль'),
          _ => tr('Not set', 'Не задан'),
        }),
      ),
      if (sv.jumpServerId.isNotEmpty)
        HmField(tr('Through', 'Через'), Text(_titleOf(sv.jumpServerId))),
      if (sv.tags.isNotEmpty)
        HmField(
          tr('Tags', 'Теги'),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [for (final t in sv.tags) HmBadge(t)],
          ),
        ),
      if (sv.hostKeys.isNotEmpty)
        HmField(
          sv.protocol == pb.ServerProtocol.SERVER_PROTOCOL_RDP
              ? tr('Trusted certificates', 'Доверенные сертификаты')
              : tr('Trusted host keys', 'Доверенные ключи хоста'),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final k in sv.hostKeys)
                SelectableText(k, style: HmText.jb(11)),
            ],
          ),
        ),
    ];
  }

  /// The passwords of services on this server.
  Widget _linked(pb.SecretEntry server) {
    final linked = widget.entries.where((x) => x.serverId == server.id);
    if (linked.isEmpty) {
      return Text(
        tr('None', 'Нет'),
        style: HmText.body.copyWith(color: HmColors.muted),
      );
    }
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        for (final x in linked)
          HmBadge(x.title, tone: x.hasTotp ? HmTone.accent : HmTone.info),
      ],
    );
  }

  /// The servers that log in with this SSH key.
  Widget _usedBy(pb.SecretEntry key) {
    final servers = widget.entries
        .where(
          (x) =>
              x.kind == pb.SecretKind.SECRET_SERVER &&
              x.server.sshKeyId == key.id,
        )
        .toList();
    if (servers.isEmpty)
      return Text(
        tr('None', 'Нет'),
        style: HmText.body.copyWith(color: HmColors.muted),
      );
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        for (final sv in servers) HmBadge(sv.title, tone: HmTone.info),
      ],
    );
  }

  Widget _recoveryCodes(pb.SecretEntry e) {
    final codes = e.recoveryCodes;
    if (codes.isEmpty) {
      return Text(
        tr('None saved', 'Не сохранены'),
        style: HmText.body.copyWith(color: HmColors.muted),
      );
    }
    final low = codes.length <= 2;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                tr('${codes.length} left', 'Осталось: ${codes.length}'),
                style: HmText.body.copyWith(
                  color: low ? HmColors.warning : HmColors.text,
                ),
              ),
            ),
            HmIconButton(
              icon: _showRecovery
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              label: _showRecovery
                  ? tr('Hide', 'Скрыть')
                  : tr('Show', 'Показать'),
              onPressed: () => _toggleRecovery(),
            ),
          ],
        ),
        if (low) ...[
          const SizedBox(height: 6),
          Text(
            tr(
              'Few codes left: make new ones on the site.',
              'Кодов почти не осталось: создайте новые на сайте.',
            ),
            style: HmText.small.copyWith(color: HmColors.warning),
          ),
        ],
        if (_showRecovery) ...[
          const SizedBox(height: 8),
          _Box(
            child: Column(
              children: [
                for (final c in codes)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        Expanded(
                          child: SelectableText(c, style: HmText.jb(13)),
                        ),
                        HmIconButton(
                          icon: Icons.copy_outlined,
                          label: tr('Copy', 'Копировать'),
                          onPressed: () => SecretClipboard.copy(
                            c,
                            tr('Recovery code', 'Код восстановления'),
                          ),
                        ),
                        if (!widget.readOnly) ...[
                          const SizedBox(width: 6),
                          HmIconButton(
                            icon: Icons.task_alt,
                            label: tr('Used — remove', 'Использован — удалить'),
                            onPressed: () => _useCode(c),
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// A secret value: hidden until shown, copied without showing.
class _Secret extends StatefulWidget {
  const _Secret(this.value, {required this.what, this.block = false});

  final String value;
  final String what;
  final bool block; // multi-line (an SSH or GPG key)

  @override
  State<_Secret> createState() => _SecretState();
}

class _SecretState extends State<_Secret> {
  bool _shown = false;

  @override
  Widget build(BuildContext context) {
    if (widget.value.isEmpty)
      return Text('—', style: HmText.body.copyWith(color: HmColors.muted));
    final text = _shown
        ? SelectableText(widget.value, style: HmText.jb(widget.block ? 11 : 13))
        : Text(
            '•' * (widget.block ? 24 : widget.value.length.clamp(8, 24)),
            style: HmText.body.copyWith(color: HmColors.muted),
          );
    final buttons = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        HmIconButton(
          icon: _shown
              ? Icons.visibility_off_outlined
              : Icons.visibility_outlined,
          label: _shown ? tr('Hide', 'Скрыть') : tr('Show', 'Показать'),
          onPressed: () => setState(() => _shown = !_shown),
        ),
        const SizedBox(width: 6),
        HmIconButton(
          icon: Icons.copy_outlined,
          label: tr('Copy', 'Копировать'),
          onPressed: () => SecretClipboard.copy(widget.value, widget.what),
        ),
      ],
    );
    if (widget.block && _shown) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          buttons,
          const SizedBox(height: 8),
          _Box(child: text),
        ],
      );
    }
    return Row(
      children: [
        Expanded(child: text),
        const SizedBox(width: 8),
        buttons,
      ],
    );
  }
}

class _Copyable extends StatelessWidget {
  const _Copyable(this.value, {required this.onCopy});

  final String value;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(
        child: SelectableText(
          value,
          style: HmText.jb(Hm.of(context).mobile ? 12 : 12),
        ),
      ),
      const SizedBox(width: 8),
      HmIconButton(
        icon: Icons.copy_outlined,
        label: tr('Copy', 'Копировать'),
        onPressed: onCopy,
      ),
    ],
  );
}

class _Link extends StatelessWidget {
  const _Link(this.url);

  final String url;

  @override
  Widget build(BuildContext context) {
    final uri = Uri.tryParse(url.contains('://') ? url : 'https://$url');
    final web = uri != null && (uri.scheme == 'http' || uri.scheme == 'https');
    return Row(
      children: [
        Expanded(child: SelectableText(url)),
        if (web) ...[
          const SizedBox(width: 8),
          HmIconButton(
            icon: Icons.open_in_new,
            label: tr('Open', 'Открыть'),
            onPressed: () =>
                launchUrl(uri, mode: LaunchMode.externalApplication),
          ),
        ],
      ],
    );
  }
}

class _Box extends StatelessWidget {
  const _Box({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: HmColors.bg,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: HmColors.border),
    ),
    child: child,
  );
}
