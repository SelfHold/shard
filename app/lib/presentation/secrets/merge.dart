import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/i18n.dart';
import '../../core/theme/colors.dart';
import '../../core/theme/layout.dart';
import '../../core/theme/typography.dart';
import '../../data/rpc/core_client.dart';
import '../../data/rpc/gen/shard.pbgrpc.dart' as pb;
import '../common/hm.dart';
import '../core/core_cubit.dart';
import 'secret_util.dart';

/// Kinds that can be merged with a password into an account.
bool canMergeWith(pb.SecretEntry a, pb.SecretEntry b) {
  if (a.id == b.id || a.conflictOf.isNotEmpty || b.conflictOf.isNotEmpty) return false;
  const others = {pb.SecretKind.SECRET_PASSWORD, pb.SecretKind.SECRET_TOTP, pb.SecretKind.SECRET_SERVER};
  return a.kind == pb.SecretKind.SECRET_PASSWORD && others.contains(b.kind) ||
      b.kind == pb.SecretKind.SECRET_PASSWORD && others.contains(a.kind);
}

/// Asks which entry to merge [entry] with, then merges ([mergeEntries]).
/// [anchor] places the list on desktops. True when something was merged.
Future<bool> pickAndMerge(
  BuildContext anchor, {
  required pb.SecretEntry entry,
  required List<pb.SecretEntry> entries,
  required List<pb.SecretGroup> groups,
}) async {
  final candidates = entries.where((e) => canMergeWith(entry, e)).toList()
    ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
  if (candidates.isEmpty) {
    Toasts.error(tr('Nothing to merge with', 'Не с чем объединить'));
    return false;
  }
  final id = await pickOption<String>(
    anchor,
    title: switch (entry.kind) {
      pb.SecretKind.SECRET_TOTP => tr('Attach to password', 'Привязать к паролю'),
      pb.SecretKind.SECRET_SERVER => tr('Link a password', 'Привязать пароль'),
      _ => tr('Merge with', 'Объединить с'),
    },
    options: {
      for (final e in candidates) e.id: [e.title, e.kind.label, if (e.username.isNotEmpty) e.username].join(' · '),
    },
  );
  if (id == null || !anchor.mounted) return false;
  return mergeEntries(anchor, a: entry, b: candidates.firstWhere((e) => e.id == id), groups: groups, entries: entries);
}

/// Merges two entries into an account: another password or a 2FA entry
/// is folded into the password (asking which value to keep where they
/// differ) and removed; a server is linked to the password. When both
/// are passwords, [a] stays. True when something was merged.
Future<bool> mergeEntries(
  BuildContext context, {
  required pb.SecretEntry a,
  required pb.SecretEntry b,
  required List<pb.SecretGroup> groups,
  required List<pb.SecretEntry> entries,
}) async {
  if (!canMergeWith(a, b)) return false;
  final into = a.kind == pb.SecretKind.SECRET_PASSWORD ? a : b;
  final from = identical(into, a) ? b : a;
  final api = context.read<CoreCubit>().api;
  if (from.kind == pb.SecretKind.SECRET_SERVER) return _link(context, api, into, from, entries);
  final form = GlobalKey<_MergeFormState>();
  pb.SecretEntry? x, y;
  try {
    x = await api.getSecret(pb.IdRequest(id: into.id));
    y = await api.getSecret(pb.IdRequest(id: from.id));
    if (!context.mounted) return false;
    final r = await showHmModal<pb.SecretEntry>(
      context,
      title: tr('Merge into an account', 'Объединить в аккаунт'),
      size: HmModalSize.lg,
      body: (_) => _MergeForm(key: form, api: api, into: x!, from: y!, groups: groups, entries: entries),
      actions: (ctx) => [
        HmButton(tr('Cancel', 'Отмена'), variant: HmVariant.neutral, expand: Hm.of(ctx).mobile, onPressed: () => Navigator.pop(ctx)),
        HmButton(
          tr('Merge', 'Объединить'),
          variant: HmVariant.primary,
          icon: Icons.call_merge,
          expand: Hm.of(ctx).mobile,
          onPressed: () async {
            final saved = await form.currentState?.save();
            if (saved != null && ctx.mounted) Navigator.pop(ctx, saved);
          },
        ),
      ],
    );
    return r != null;
  } catch (e) {
    Toasts.error(tr('Could not merge', 'Не удалось объединить'), errorText(e));
    return false;
  } finally {
    x?.clear();
    y?.clear();
  }
}

/// A password and a server: only a link, nothing to ask but a yes.
Future<bool> _link(BuildContext context, pb.ShardClient api, pb.SecretEntry pw, pb.SecretEntry server, List<pb.SecretEntry> entries) async {
  final before = entries.where((e) => e.id == pw.serverId && e.id != server.id).firstOrNull;
  final ok = await confirm(
    context,
    title: tr('Link to the server?', 'Привязать к серверу?'),
    message: [
      tr(
        '“${pw.title}” will be shown under the server “${server.title}”: a service that runs there.',
        '«${pw.title}» будет показан под сервером «${server.title}» как сервис, работающий на нём.',
      ),
      if (before != null) tr('It is linked to “${before.title}” now.', 'Сейчас он привязан к «${before.title}».'),
    ].join('\n'),
    action: tr('Link', 'Привязать'),
  );
  if (!ok) return false;
  pb.SecretEntry? full;
  try {
    full = await api.getSecret(pb.IdRequest(id: pw.id));
    final into = _base(full)
      ..serverId = server.id
      ..serverSet = true;
    await api.mergeSecrets(pb.MergeSecretsRequest(into: into, fromId: server.id, fromVersion: server.version));
    into.clear();
    Toasts.success(tr('Linked', 'Привязано'), server.title);
    return true;
  } catch (e) {
    Toasts.error(tr('Could not link', 'Не удалось привязать'), errorText(e));
    return false;
  } finally {
    full?.clear();
  }
}

/// The fields of an opened password a merge sends back, 2FA included.
pb.SecretEntry _base(pb.SecretEntry e) => pb.SecretEntry(
  id: e.id,
  version: e.version,
  kind: pb.SecretKind.SECRET_PASSWORD,
  title: e.title,
  groupId: e.groupId,
  username: e.username,
  url: e.url,
  password: e.password,
  notes: e.notes,
  totpSecret: e.hasTotp ? e.totpSecret : null,
  totpAlgorithm: e.hasTotp ? e.totpAlgorithm : null,
  totpDigits: e.hasTotp ? e.totpDigits : null,
  totpPeriod: e.hasTotp ? e.totpPeriod : null,
  recoveryCodes: e.hasTotp ? e.recoveryCodes : null,
  totpSet: e.hasTotp ? true : null,
);

/// Which value to keep of a field the two entries fill differently.
enum _Pick { into, from, both }

/// One field the user is asked about.
class _Question {
  _Question(this.label, this.into, this.from, {this.secret = false, this.joinable = false});

  final String label;
  final String into, from; // as shown
  final bool secret;
  final bool joinable; // notes: both can be kept
  _Pick pick = _Pick.into;
}

class _MergeForm extends StatefulWidget {
  const _MergeForm({super.key, required this.api, required this.into, required this.from, required this.groups, required this.entries});

  final pb.ShardClient api; // read before the modal: it may be outside the provider
  final pb.SecretEntry into, from; // opened
  final List<pb.SecretGroup> groups;
  final List<pb.SecretEntry> entries;

  @override
  State<_MergeForm> createState() => _MergeFormState();
}

class _MergeFormState extends State<_MergeForm> {
  final _q = <String, _Question>{};
  bool _reveal = false;
  bool _busy = false;
  String? _error;

  pb.SecretEntry get _a => widget.into;
  pb.SecretEntry get _b => widget.from;
  bool get _fromTotp => _b.kind == pb.SecretKind.SECRET_TOTP;
  bool get _aTotp => _a.hasTotp;
  bool get _bTotp => _fromTotp || _b.hasTotp;

  String _group(String id) => widget.groups.where((g) => g.id == id).firstOrNull?.name ?? '';
  String _server(String id) => widget.entries.where((e) => e.id == id).firstOrNull?.title ?? '';
  String _totp(pb.SecretEntry e) {
    final n = e.recoveryCodes.length;
    return '${e.totpAlgorithm} · ${e.totpDigits} · ${e.totpPeriod} s · ${tr('$n recovery codes', 'кодов восстановления: $n')}';
  }

  @override
  void initState() {
    super.initState();
    void ask(String key, String label, String a, String b, {bool secret = false, bool joinable = false}) {
      if (a.trim().isNotEmpty && b.trim().isNotEmpty && a.trim() != b.trim()) {
        _q[key] = _Question(label, a, b, secret: secret, joinable: joinable);
      }
    }

    ask('title', tr('Title', 'Название'), _a.title, _b.title);
    ask('username', tr('Login', 'Логин'), _a.username, _b.username);
    if (!_fromTotp) ask('password', tr('Password', 'Пароль'), _a.password, _b.password, secret: true);
    ask('url', 'URL', _a.url, _b.url);
    ask('notes', tr('Notes', 'Описание'), _a.notes, _b.notes, joinable: true);
    ask('group', tr('Group', 'Группа'), _group(_a.groupId), _group(_b.groupId));
    if (_aTotp && _bTotp && _a.totpSecret != _b.totpSecret) {
      // Its parameters tell the two apart; the secrets stay hidden.
      _q['totp'] = _Question('2FA', _totp(_a), _totp(_b));
    }
    if (!_fromTotp) ask('server', tr('Server', 'Сервер'), _server(_a.serverId), _server(_b.serverId));
  }

  /// The value to keep: the asked one, else whichever is filled.
  String _take(String key, String a, String b) {
    final q = _q[key];
    if (q == null) return a.trim().isNotEmpty ? a : b;
    return switch (q.pick) {
      _Pick.into => a,
      _Pick.from => b,
      _Pick.both => '$a\n\n$b',
    };
  }

  Future<pb.SecretEntry?> save() async {
    if (_busy) return null;
    final into = _base(_a)
      ..title = _take('title', _a.title, _b.title)
      ..username = _take('username', _a.username, _b.username)
      ..password = _fromTotp ? _a.password : _take('password', _a.password, _b.password)
      ..url = _take('url', _a.url, _b.url)
      ..notes = _take('notes', _a.notes, _b.notes)
      ..groupId = _q['group']?.pick == _Pick.from || _a.groupId.isEmpty ? _b.groupId : _a.groupId;
    if (!_fromTotp) {
      into
        ..serverId = _q['server']?.pick == _Pick.from || _a.serverId.isEmpty ? _b.serverId : _a.serverId
        ..serverSet = true;
    }
    // The 2FA: the password's own unless the other one was picked, or it
    // has none (the core then takes the other entry's).
    final takeB = _bTotp && (!_aTotp || _q['totp']?.pick == _Pick.from);
    if (takeB) {
      into
        ..clearTotpSecret()
        ..clearTotpAlgorithm()
        ..clearTotpDigits()
        ..clearTotpPeriod()
        ..recoveryCodes.clear()
        ..clearTotpSet();
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final saved = await widget.api.mergeSecrets(pb.MergeSecretsRequest(into: into, fromId: _b.id, fromVersion: _b.version));
      Toasts.success(tr('Merged', 'Объединено'), saved.title);
      return saved;
    } catch (e) {
      if (mounted) setState(() => _error = errorText(e));
      return null;
    } finally {
      into.clear();
      if (mounted) setState(() => _busy = false);
    }
  }

  String _shown(_Question q, String v) => q.secret && !_reveal ? '•' * v.length.clamp(8, 16) : v;

  @override
  Widget build(BuildContext context) {
    final secrets = _q.values.any((q) => q.secret);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _fromTotp
              ? tr(
                  'The 2FA codes of “${_b.title}” move into the password “${_a.title}”; the 2FA entry is removed on all devices.',
                  '2FA-коды «${_b.title}» переносятся в пароль «${_a.title}»; запись 2FA удаляется на всех устройствах.',
                )
              : tr(
                  '“${_b.title}” is merged into “${_a.title}” and removed on all devices.',
                  '«${_b.title}» объединяется с «${_a.title}» и удаляется на всех устройствах.',
                ),
          style: HmText.body,
        ),
        const SizedBox(height: 12),
        if (_q.isEmpty)
          HmBanner(
            tr('The entries do not contradict each other: nothing to choose.', 'Записи не противоречат друг другу: выбирать нечего.'),
          )
        else ...[
          Text(tr('These fields differ. Which value to keep?', 'Эти поля различаются. Какое значение оставить?'), style: HmText.bodyStrong),
          const SizedBox(height: 8),
          if (secrets)
            HmToggleRow(
              label: tr('Show secret values', 'Показать секретные значения'),
              value: _reveal,
              onChanged: (v) => setState(() => _reveal = v),
            ),
          for (final q in _q.values) ...[
            const SizedBox(height: 10),
            HmSelect<_Pick>(
              label: q.label,
              options: {
                _Pick.into: '${_shown(q, q.into)}  —  ${_a.title}',
                _Pick.from: '${_shown(q, q.from)}  —  ${_b.title}',
                if (q.joinable) _Pick.both: tr('Keep both', 'Оставить оба'),
              },
              value: q.pick,
              onChanged: (v) => setState(() => q.pick = v),
            ),
          ],
        ],
        if (_error != null) ...[const SizedBox(height: 12), HmBanner(_error!, tone: HmTone.error)],
        if (_busy) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              const SizedBox.square(dimension: 14, child: HmSpinner()),
              const SizedBox(width: 10),
              Text(tr('Merging…', 'Объединение…'), style: HmText.small.copyWith(color: HmColors.muted)),
            ],
          ),
        ],
      ],
    );
  }
}
