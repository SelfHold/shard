import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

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
import 'merge.dart';
import 'password_import.dart';
import 'secret_card.dart';
import 'secret_editor.dart';
import 'secret_util.dart';
import 'totp.dart';
import 'totp_import.dart';
import 'vpn_file.dart';

/// Group filter: every entry, or the entries without a (known) group.
/// The label filter uses the same two, or "key\nvalue".
const _all = '*all';
const _none = '*none';

/// The password safe: groups and entries. The list holds no secrets; an
/// entry is opened (decrypted by the core) only while its card is shown.
class SecretsScreen extends StatefulWidget {
  const SecretsScreen({super.key});

  @override
  State<SecretsScreen> createState() => _SecretsScreenState();
}

class _SecretsScreenState extends State<SecretsScreen> {
  List<pb.SecretGroup> _groups = [];
  List<pb.SecretEntry> _entries = [];
  SecretLabels _labels = SecretLabels.empty;
  String _label = _all;
  int _broken = 0;
  bool _loading = true;
  String? _error;
  String _group = _all;
  SafeTab _tab = SafeTab.passwords;
  final _picked = <String>{}; // ids ticked in the list
  bool _bulkBusy = false;
  TotpCodes? _codes; // while a list that shows codes is open
  final _expanded = <String>{}; // server rows showing their passwords
  final _query = TextEditingController();
  final _groupScroll = ScrollController(); // desktop: the groups column
  final _tableScroll = ScrollController(); // desktop: the list's rows

  late final CoreCubit _core;

  bool get _totp => _tab == SafeTab.totp;

  /// Tabs that show 2FA codes: of 2FA entries, of accounts (passwords
  /// with 2FA), and of the accounts under an expanded server.
  bool get _showsCodes => _totp || _tab == SafeTab.passwords || _tab == SafeTab.servers;

  /// Apps label passwords and servers only.
  bool get _labelled => _tab == SafeTab.passwords || _tab == SafeTab.servers;

  @override
  void initState() {
    super.initState();
    _core = context.read<CoreCubit>();
    _codes = TotpCodes(_core.api);
    _load();
  }

  @override
  void dispose() {
    _query.dispose();
    _groupScroll.dispose();
    _tableScroll.dispose();
    _codes?.dispose();
    super.dispose();
  }

  void _setTab(SafeTab tab) {
    setState(() {
      _tab = tab;
      _picked.clear();
      if (_showsCodes) {
        _codes ??= TotpCodes(_core.api);
      } else {
        _codes?.dispose();
        _codes = null;
      }
    });
  }

  /// Entries of the tab shown. The 2FA list also has the accounts:
  /// passwords that carry their 2FA codes.
  List<pb.SecretEntry> get _listed => _entries.where((e) => SafeTab.of(e.kind) == _tab || _totp && e.hasTotp).toList();

  /// Passwords linked to each server, by server id.
  Map<String, List<pb.SecretEntry>> get _byServer {
    final out = <String, List<pb.SecretEntry>>{};
    for (final e in _entries) {
      if (e.serverId.isNotEmpty) (out[e.serverId] ??= []).add(e);
    }
    for (final l in out.values) {
      l.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    }
    return out;
  }

  Future<void> _load({bool quiet = false}) async {
    if (!quiet) setState(() => _loading = true);
    try {
      final r = await _core.api.listSecrets(pb.Empty());
      if (!mounted) return;
      setState(() {
        _groups = r.groups;
        _entries = r.entries;
        _picked.retainAll({for (final e in r.entries) e.id});
        _expanded.retainAll({for (final e in r.entries) e.id});
        _labels = SecretLabels(r.labelKinds);
        _broken = r.broken;
        _error = null;
        _loading = false;
        _codes?.refresh();
        if (_group != _all && _group != _none && !_groups.any((g) => g.id == _group)) _group = _all;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = errorText(e);
        _loading = false;
      });
    }
  }

  Map<String, pb.SecretGroup> get _groupById => {for (final g in _groups) g.id: g};

  List<pb.SecretEntry> get _shown {
    final known = _groupById;
    final q = _query.text.trim().toLowerCase();
    return _listed.where((e) {
      final inGroup = switch (_group) {
        _all => true,
        _none => !known.containsKey(e.groupId),
        _ => e.groupId == _group,
      };
      if (!inGroup || !_labelMatches(e)) return false;
      if (q.isEmpty) return true;
      return [
        e.title,
        e.username,
        e.url,
        e.address,
        e.comment,
        e.fingerprint,
        e.server.folder,
        ...e.server.tags,
        for (final l in e.labels.entries) _labels.valueName(l.key, l.value),
      ].any((s) => s.toLowerCase().contains(q));
    }).toList();
  }

  bool _labelMatches(pb.SecretEntry e) {
    if (!_labelled || _label == _all) return true;
    if (_label == _none) return e.labels.isEmpty;
    final i = _label.indexOf('\n');
    return e.labels[_label.substring(0, i)] == _label.substring(i + 1);
  }

  /// The label filter: every label an app named or an entry carries.
  /// Null when there are none.
  Widget? _labelFilter() {
    if (!_labelled) return null;
    final listed = _listed;
    final options = <String, String>{};
    for (final key in _labels.keys(listed)) {
      final values = {..._labels.values(key).keys, for (final e in listed) ?e.labels[key]};
      for (final v in values) {
        options['$key\n$v'] = _labels.describe(key, v);
      }
    }
    if (options.isEmpty) return null;
    return SizedBox(
      width: 240,
      child: HmSelect<String>(
        label: tr('Label', 'Метка'),
        showLabel: false,
        options: {_all: tr('All labels', 'Все метки'), _none: tr('No label', 'Без метки'), ...options},
        value: options.containsKey(_label) || _label == _none ? _label : _all,
        onChanged: (v) => setState(() => _label = v),
      ),
    );
  }

  int _count(String group) {
    final known = _groupById;
    final listed = _listed;
    return switch (group) {
      _all => listed.length,
      _none => listed.where((e) => !known.containsKey(e.groupId)).length,
      _ => listed.where((e) => e.groupId == group).length,
    };
  }

  Future<void> _add() async {
    final group = _group == _all || _group == _none ? '' : _group;
    final saved = await showSecretEditor(
      context,
      groups: _groups,
      entries: _entries,
      labels: _labels,
      initialGroup: group,
      kinds: _tab.kinds,
    );
    if (saved != null) await _load(quiet: true);
  }

  Future<void> _import() async {
    final group = _group == _all || _group == _none ? '' : _group;
    final show = _totp ? showTotpImport : showPasswordImport;
    final n = await show(context, groups: _groups, initialGroup: group);
    if (n != null && mounted) await _load(quiet: true);
  }

  /// No engine yet (no storage, or too few): the core serves the safe from
  /// this device's copy, read only.
  bool get _readOnly => !(_core.state.state?.ready ?? false);

  Future<void> _open(pb.SecretEntry e) async {
    await showSecretCard(context, entry: e, groups: _groups, entries: _entries, labels: _labels, readOnly: _readOnly);
    if (mounted) await _load(quiet: true);
  }

  /// Only what the filters show is worked on: an entry hidden by the
  /// search is never moved or deleted unseen.
  Future<void> _movePicked(BuildContext anchor, List<pb.SecretEntry> picked) async {
    final group = await pickOption<String>(
      anchor,
      title: tr('Move to group', 'Перенести в группу'),
      options: {'': tr('No group', 'Без группы'), for (final g in _groups) g.id: g.name},
    );
    if (group == null || !mounted) return;
    await _bulk(
      picked,
      () => _core.api.moveSecrets(pb.MoveSecretsRequest(ids: picked.map((e) => e.id), groupId: group)),
      done: (n) => tr('Moved: $n', 'Перенесено: $n'),
      failed: tr('Could not move', 'Не удалось перенести'),
    );
  }

  Future<void> _deletePicked(List<pb.SecretEntry> all) async {
    // An account in the 2FA list is a password: it is deleted from Passwords.
    final picked = _totp ? all.where((e) => e.kind == pb.SecretKind.SECRET_TOTP).toList() : all;
    if (picked.isEmpty) {
      Toasts.error(tr('Accounts are deleted in Passwords', 'Аккаунты удаляются в разделе «Пароли»'));
      return;
    }
    const listed = 5;
    final more = picked.length - listed;
    final names = [for (final e in picked.take(listed)) '• ${e.title}', if (more > 0) tr('and $more more', 'и ещё $more')].join('\n');
    final ok = await confirm(
      context,
      title: tr('Delete selected entries (${picked.length})?', 'Удалить выбранные записи (${picked.length})?'),
      message: tr('They will be deleted on all devices:\n$names', 'Они будут удалены на всех устройствах:\n$names'),
      action: tr('Delete', 'Удалить'),
      destructive: true,
    );
    if (!ok || !mounted) return;
    await _bulk(
      picked,
      () => _core.api.deleteSecrets(pb.DeleteSecretsRequest(ids: picked.map((e) => e.id))),
      done: (n) => tr('Deleted: $n', 'Удалено: $n'),
      failed: tr('Could not delete', 'Не удалось удалить'),
    );
  }

  Future<void> _bulk(
    List<pb.SecretEntry> picked,
    Future<pb.SecretsChangedReply> Function() run, {
    required String Function(int) done,
    required String failed,
  }) async {
    setState(() => _bulkBusy = true);
    try {
      final r = await run();
      Toasts.success(done(r.changed));
      if (!mounted) return;
      _picked.removeAll(picked.map((e) => e.id));
      await _load(quiet: true);
    } catch (err) {
      Toasts.error(failed, errorText(err));
    } finally {
      if (mounted) setState(() => _bulkBusy = false);
    }
  }

  Future<void> _delete(pb.SecretEntry e) async {
    final ok = await confirm(
      context,
      title: tr('Delete entry?', 'Удалить запись?'),
      message: tr('“${e.title}” will be deleted on all devices.', '«${e.title}» будет удалена на всех устройствах.'),
      action: tr('Delete', 'Удалить'),
      destructive: true,
    );
    if (!ok) return;
    try {
      await _core.api.deleteSecret(pb.IdRequest(id: e.id));
      Toasts.success(tr('Deleted', 'Удалено'));
      await _load(quiet: true);
    } catch (err) {
      Toasts.error(tr('Could not delete', 'Не удалось удалить'), errorText(err));
    }
  }

  Future<void> _merge(BuildContext anchor, pb.SecretEntry e) async {
    final done = await pickAndMerge(anchor, entry: e, entries: _entries, groups: _groups);
    if (done && mounted) await _load(quiet: true);
  }

  Future<void> _mergePicked(List<pb.SecretEntry> picked) async {
    final done = await mergeEntries(context, a: picked[0], b: picked[1], groups: _groups, entries: _entries);
    if (!done || !mounted) return;
    _picked.removeAll(picked.map((e) => e.id));
    await _load(quiet: true);
  }

  /// Removes a password from its server; the password itself stays.
  Future<void> _unlink(pb.SecretEntry e) async {
    pb.SecretEntry? full;
    try {
      full = await _core.api.getSecret(pb.IdRequest(id: e.id));
      final req = pb.SecretEntry(
        id: full.id,
        version: full.version,
        kind: full.kind,
        title: full.title,
        groupId: full.groupId,
        username: full.username,
        url: full.url,
        password: full.password,
        notes: full.notes,
        serverSet: true,
      );
      await _core.api.putSecret(req);
      req.clear();
      Toasts.success(tr('Unlinked', 'Отвязано'), e.title);
      if (mounted) await _load(quiet: true);
    } catch (err) {
      Toasts.error(tr('Could not unlink', 'Не удалось отвязать'), errorText(err));
    } finally {
      full?.clear();
    }
  }

  void _toggle(String id) => setState(() => _expanded.contains(id) ? _expanded.remove(id) : _expanded.add(id));

  /// Under an expanded server: the passwords of the services on it.
  Widget? _serverDetail(pb.SecretEntry sv, Map<String, List<pb.SecretEntry>> byServer, bool readOnly) {
    final linked = byServer[sv.id];
    if (sv.kind != pb.SecretKind.SECRET_SERVER || linked == null || !_expanded.contains(sv.id)) return null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final e in linked)
          _LinkedRow(
            entry: e,
            codes: _codes,
            onOpen: () => _open(e),
            onCopy: () => _quickCopy(e),
            onUnlink: readOnly ? null : () => _unlink(e),
          ),
      ],
    );
  }

  /// Copies what the row is for: the password (opened for this moment
  /// only), the SSH public key or the wallet address.
  Future<void> _quickCopy(pb.SecretEntry e) async {
    try {
      switch (e.kind) {
        case pb.SecretKind.SECRET_TOTP:
          if (_codes != null) await copyTotp(_codes!, e.id);
        case pb.SecretKind.SECRET_PASSWORD when _totp:
          if (_codes != null) await copyTotp(_codes!, e.id);
        case pb.SecretKind.SECRET_SSH || pb.SecretKind.SECRET_GPG:
          await SecretClipboard.copyPlain(e.publicKey, tr('Public key', 'Публичный ключ'));
        case pb.SecretKind.SECRET_WEB3:
          await SecretClipboard.copyPlain(e.address, tr('Address', 'Адрес'));
        case pb.SecretKind.SECRET_VPN:
          if (!e.isVpnKey) {
            await SecretClipboard.copyPlain(e.url, tr('Address', 'Адрес'));
            break;
          }
          final full = await _core.api.getSecret(pb.IdRequest(id: e.id));
          final key = full.config.trim();
          full.clear();
          await SecretClipboard.copy(key, tr('Key', 'Ключ'));
        case pb.SecretKind.SECRET_SERVER:
          await SecretClipboard.copyPlain(sshTarget(e), tr('Address', 'Адрес'));
        default:
          final full = await _core.api.getSecret(pb.IdRequest(id: e.id));
          final pw = full.password;
          full.clear();
          await SecretClipboard.copy(pw, tr('Password', 'Пароль'));
      }
    } catch (err) {
      Toasts.error(tr('Could not copy', 'Не удалось скопировать'), errorText(err));
    }
  }

  Future<void> _editGroup([pb.SecretGroup? g]) async {
    final r = await showGroupEditor(context, group: g, entries: g == null ? 0 : _entries.where((e) => e.groupId == g.id).length);
    if (r == null) return;
    // A new group is selected; a deleted one falls back to all entries.
    setState(() => _group = g == null ? r.id : (r.id.isEmpty ? _all : _group));
    await _load(quiet: true);
  }

  @override
  Widget build(BuildContext context) {
    final hm = Hm.of(context);
    final readOnly = !(context.select<CoreCubit, bool>((c) => c.state.state?.ready ?? false));
    final groups = _groupById;
    final selected = groups[_group];
    final labelFilter = _labelFilter();
    final shown = _shown;
    final picked = readOnly ? const <pb.SecretEntry>[] : shown.where((e) => _picked.contains(e.id)).toList();
    final showNone = _groups.isNotEmpty && _count(_none) > 0;
    final byServer = _byServer;
    final canMergePicked = picked.length == 2 && canMergeWith(picked[0], picked[1]);
    final groupList = _GroupList(
      groups: _groups,
      selected: _group,
      showNone: showNone,
      count: _count,
      onSelect: (id) {
        setState(() {
          _group = id;
          _picked.clear();
        });
        if (_tableScroll.hasClients) _tableScroll.jumpTo(0);
      },
      onAdd: readOnly ? null : () => _editGroup(),
      horizontal: hm.mobile,
      scroll: hm.mobile ? null : _groupScroll,
    );
    final table = HmTable<pb.SecretEntry>(
      items: shown,
      fill: true, // desktop: only the rows scroll
      scrollController: _tableScroll,
      isPicked: readOnly ? null : (e) => _picked.contains(e.id),
      onPick: readOnly
          ? null
          : (items, on) => setState(() {
              final ids = items.map((e) => e.id);
              on ? _picked.addAll(ids) : _picked.removeAll(ids);
            }),
      loading: _loading,
      error: _error,
      emptyText: _query.text.isNotEmpty
          ? tr('Nothing found', 'Ничего не найдено')
          : (_listed.isEmpty
                ? switch (_tab) {
                    SafeTab.passwords => tr('No passwords yet', 'Паролей пока нет'),
                    SafeTab.keys => tr('No keys yet', 'Ключей пока нет'),
                    SafeTab.servers => tr('No servers yet', 'Серверов пока нет'),
                    SafeTab.vpn => tr('No VPNs yet', 'VPN пока нет'),
                    SafeTab.totp => tr('No 2FA codes yet', '2FA-кодов пока нет'),
                  }
                : tr('No entries in this group', 'В группе нет записей')),
      emptyIcon: _query.text.isNotEmpty
          ? Icons.search_off
          : switch (_tab) {
              SafeTab.passwords => Icons.password_outlined,
              SafeTab.keys => Icons.key_outlined,
              SafeTab.servers => Icons.dns_outlined,
              SafeTab.vpn => Icons.vpn_lock_outlined,
              SafeTab.totp => Icons.pin_outlined,
            },
      emptyAction: _query.text.isEmpty && !_loading && !readOnly
          ? HmButton(
              switch (_tab) {
                SafeTab.passwords => tr('Add password', 'Добавить пароль'),
                SafeTab.keys => tr('Add key', 'Добавить ключ'),
                SafeTab.servers => tr('Add server', 'Добавить сервер'),
                SafeTab.vpn => tr('Add VPN', 'Добавить VPN'),
                SafeTab.totp => tr('Add 2FA code', 'Добавить 2FA-код'),
              },
              icon: Icons.add,
              onPressed: _add,
            )
          : null,
      search: HmSearchField(controller: _query, placeholder: tr('Search…', 'Поиск…'), onChanged: (_) => setState(() {})),
      controls: [
        ?labelFilter,
        if (!readOnly) ...[
          HmButton(tr('Add', 'Добавить'), variant: HmVariant.primary, icon: Icons.add, onPressed: _add),
          if (_totp)
            HmButton(tr('From link', 'Из ссылки'), icon: Icons.link, onPressed: _import)
          else if (_tab == SafeTab.passwords)
            HmButton(tr('Import', 'Импорт'), icon: Icons.file_download_outlined, onPressed: _import),
        ],
        if (selected != null && !readOnly)
          HmButton(tr('Edit group', 'Изменить группу'), icon: Icons.edit_outlined, onPressed: () => _editGroup(selected)),
      ],
      onRefresh: () => _load(),
      onTap: _open,
      rowStatus: (e) => e.conflictOf.isNotEmpty ? HmStatus.error : null,
      columns: _totp ? _totpColumns(groups) : _passwordColumns(groups, byServer),
      detail: _tab == SafeTab.servers ? (e) => _serverDetail(e, byServer, readOnly) : null,
      actions: (e) => [
        if (_tab == SafeTab.servers && byServer.containsKey(e.id))
          HmActionButton(
            icon: _expanded.contains(e.id) ? Icons.expand_less : Icons.expand_more,
            label: _expanded.contains(e.id)
                ? tr('Hide passwords', 'Скрыть пароли')
                : tr('Show passwords (${byServer[e.id]!.length})', 'Показать пароли (${byServer[e.id]!.length})'),
            kind: HmAction.neutral,
            onPressed: () => _toggle(e.id),
          ),
        if (_totp)
          HmActionButton(
            icon: Icons.copy_outlined,
            label: tr('Copy code', 'Копировать код'),
            kind: HmAction.neutral,
            onPressed: () => _quickCopy(e),
          ),
        if (!_totp) ..._passwordActions(e),
        if (!readOnly &&
            (e.kind == pb.SecretKind.SECRET_PASSWORD && !_totp ||
                e.kind == pb.SecretKind.SECRET_TOTP ||
                e.kind == pb.SecretKind.SECRET_SERVER) &&
            e.conflictOf.isEmpty)
          Builder(
            builder: (anchor) => HmActionButton(
              icon: Icons.call_merge,
              label: switch (e.kind) {
                pb.SecretKind.SECRET_TOTP => tr('Attach to password', 'Привязать к паролю'),
                pb.SecretKind.SECRET_SERVER => tr('Link a password', 'Привязать пароль'),
                _ => tr('Merge into an account', 'Объединить в аккаунт'),
              },
              kind: HmAction.neutral,
              onPressed: () => _merge(anchor, e),
            ),
          ),
        // An account is deleted from Passwords, not from the 2FA list.
        if (!readOnly && !(_totp && e.kind == pb.SecretKind.SECRET_PASSWORD))
          HmActionButton(icon: Icons.delete_outline, label: tr('Delete', 'Удалить'), kind: HmAction.delete, onPressed: () => _delete(e)),
      ],
    );
    final modes = HmSegmented<SafeTab>(
      options: {for (final t in SafeTab.values) t: hm.mobile && t == SafeTab.totp ? '2FA' : t.label},
      value: _tab,
      onChanged: _setTab,
    );
    final header = <Widget>[
      HmPageTitle(tr('Passwords', 'Пароли')),
      modes,
      if (readOnly)
        HmBanner(
          tr(
            'No storage is available: this is the copy kept on this device. Codes and passwords can be read; changes are possible once storages are back.',
            'Хранилища недоступны: показана копия на этом устройстве. Коды и пароли можно читать; изменения — когда хранилища вернутся.',
          ),
          tone: HmTone.warning,
        ),
      if (_broken > 0)
        HmBanner(
          tr('$_broken records could not be opened with this vault’s key.', 'Не удалось открыть записей: $_broken (не тот ключ vault).'),
          tone: HmTone.error,
        ),
    ];
    return BlocListener<CoreCubit, CoreState>(
      listenWhen: (a, b) =>
          a.treeRev != b.treeRev || a.secretsRev != b.secretsRev || (a.state?.ready ?? false) != (b.state?.ready ?? false),
      listener: (_, _) => _load(quiet: true),
      child: Column(
        children: [
          Expanded(
            child: hm.mobile
                ? HmPage(onRefresh: () => _load(quiet: true), children: [...header, groupList, table])
                : _desktop(hm, header, groupList, table),
          ),
          if (picked.isNotEmpty)
            _BulkBar(
              count: picked.length,
              busy: _bulkBusy,
              onMove: (anchor) => _movePicked(anchor, picked),
              onMerge: canMergePicked && !_bulkBusy ? () => _mergePicked(picked) : null,
              onDelete: () => _deletePicked(picked),
              onClear: () => setState(_picked.clear),
            ),
        ],
      ),
    );
  }

  List<HmColumn<pb.SecretEntry>> _totpColumns(Map<String, pb.SecretGroup> groups) => [
    HmColumn(
      label: tr('Title', 'Название'),
      flex: 3,
      minWidth: 200,
      sortKey: (e) => e.title.toLowerCase(),
      cell: (e) => _TitleCell(entry: e, group: _group == _all ? groups[e.groupId] : null, account: e.kind == pb.SecretKind.SECRET_PASSWORD),
    ),
    HmColumn(
      label: tr('Account', 'Аккаунт'),
      flex: 2,
      minWidth: 160,
      cardIf: (e) => e.username.isNotEmpty,
      sortKey: (e) => e.username.toLowerCase(),
      cell: (e) => Text(e.username, maxLines: 1, overflow: TextOverflow.ellipsis),
    ),
    HmColumn(
      label: tr('Code', 'Код'),
      width: 230,
      cell: (e) => Align(
        alignment: Alignment.centerLeft,
        child: TotpCodeView(codes: _codes!, id: e.id),
      ),
    ),
    HmColumn(
      label: tr('Recovery', 'Резервные'),
      width: 110,
      sortKey: (e) => e.recoveryLeft,
      cell: (e) => Align(
        alignment: Alignment.centerLeft,
        child: HmBadge(
          '${e.recoveryLeft}',
          tone: e.recoveryLeft == 0 ? HmTone.neutral : (e.recoveryLeft <= 2 ? HmTone.warning : HmTone.ok),
        ),
      ),
    ),
  ];

  List<Widget> _passwordActions(pb.SecretEntry e) => [
    if (_tab == SafeTab.passwords && e.username.isNotEmpty)
      HmActionButton(
        icon: Icons.person_outline,
        label: tr('Copy login', 'Копировать логин'),
        kind: HmAction.neutral,
        onPressed: () => SecretClipboard.copyPlain(e.username, tr('Login', 'Логин')),
      ),
    HmActionButton(
      icon: Icons.copy_outlined,
      label: switch (e.kind) {
        pb.SecretKind.SECRET_SSH || pb.SecretKind.SECRET_GPG => tr('Copy public key', 'Копировать публичный ключ'),
        pb.SecretKind.SECRET_VPN when e.isVpnKey => tr('Copy key', 'Копировать ключ'),
        pb.SecretKind.SECRET_WEB3 || pb.SecretKind.SECRET_SERVER || pb.SecretKind.SECRET_VPN => tr('Copy address', 'Копировать адрес'),
        _ => tr('Copy password', 'Копировать пароль'),
      },
      kind: HmAction.neutral,
      onPressed: () => _quickCopy(e),
    ),
    if (canInstallKey(e))
      HmActionButton(
        icon: Icons.install_desktop,
        label: tr('Install locally', 'Установить локально'),
        kind: HmAction.success,
        onPressed: () => installKey(context, e),
      ),
  ];

  List<HmColumn<pb.SecretEntry>> _passwordColumns(Map<String, pb.SecretGroup> groups, Map<String, List<pb.SecretEntry>> byServer) {
    final titles = {for (final e in _entries) e.id: e.title};
    final accounts = _tab == SafeTab.passwords && _listed.any((e) => e.hasTotp);
    return [
      HmColumn(
        label: tr('Title', 'Название'),
        flex: 3,
        minWidth: 220,
        sortKey: (e) => e.title.toLowerCase(),
        cell: (e) => _TitleCell(
          entry: e,
          group: _group == _all ? groups[e.groupId] : null,
          labels: _labels,
          server: titles[e.serverId],
          linked: byServer[e.id]?.length ?? 0,
        ),
      ),
      HmColumn(
        label: switch (_tab) {
          SafeTab.keys => tr('Key', 'Ключ'),
          SafeTab.servers || SafeTab.vpn => tr('Address', 'Адрес'),
          _ => tr('Login', 'Логин'),
        },
        flex: 3,
        minWidth: 180,
        cardIf: (e) => _subtitle(e).isNotEmpty,
        sortKey: (e) => _subtitle(e).toLowerCase(),
        cell: (e) => Text(_subtitle(e), maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      if (_tab == SafeTab.keys || _tab == SafeTab.vpn)
        HmColumn(
          label: tr('Type', 'Тип'),
          width: _tab == SafeTab.vpn ? 180 : 120,
          sortKey: (e) => e.kind.value,
          cell: (e) => Align(
            alignment: Alignment.centerLeft,
            child: _KindBadge(entry: e),
          ),
        ),
      if (accounts && _codes != null)
        HmColumn(
          label: '2FA',
          width: 230,
          cardIf: (e) => e.hasTotp,
          cell: (e) => Align(
            alignment: Alignment.centerLeft,
            child: e.hasTotp ? TotpCodeView(codes: _codes!, id: e.id) : const SizedBox.shrink(),
          ),
        ),
      HmColumn(
        label: tr('Changed', 'Изменена'),
        width: 180,
        mobile: false,
        sortKey: (e) => e.updatedUnix.toInt(),
        cell: (e) => Text(formatTime(e.updatedUnix)),
      ),
    ];
  }

  static String _subtitle(pb.SecretEntry e) => switch (e.kind) {
    pb.SecretKind.SECRET_SSH => e.fingerprint,
    pb.SecretKind.SECRET_GPG => e.comment.isNotEmpty ? e.comment : e.fingerprint,
    pb.SecretKind.SECRET_WEB3 => e.address,
    pb.SecretKind.SECRET_SERVER => sshTarget(e),
    pb.SecretKind.SECRET_VPN => e.vpnSubtitle,
    _ => e.username.isNotEmpty ? e.username : e.url,
  };

  /// Desktop: the title, tabs and banners stay put; of the groups and of
  /// the list only their rows scroll, each on its own ([HmTable.fill]).
  Widget _desktop(Hm hm, List<Widget> header, Widget groupList, Widget table) {
    return Padding(
      padding: EdgeInsets.fromLTRB(hm.pageX, hm.pageY, hm.pageX, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final w in header) ...[w, SizedBox(height: hm.gapLg)],
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 240,
                  child: Padding(
                    padding: EdgeInsets.only(bottom: hm.pageBottom),
                    child: groupList,
                  ),
                ),
                SizedBox(width: hm.gapMd),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(bottom: hm.pageBottom),
                    child: table,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// What to do with the ticked entries. It stays under the scrolled list,
/// so it is in reach from any row.
class _BulkBar extends StatelessWidget {
  const _BulkBar({
    required this.count,
    required this.busy,
    required this.onMove,
    required this.onMerge,
    required this.onDelete,
    required this.onClear,
  });

  final int count;
  final bool busy;
  final void Function(BuildContext anchor) onMove;
  final VoidCallback? onMerge; // two entries that make an account
  final VoidCallback onDelete;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final hm = Hm.of(context);
    final text = Text(tr('Selected: $count', 'Выбрано: $count'), style: HmText.body);
    final clear = HmIconButton(icon: Icons.close, label: tr('Clear selection', 'Снять выделение'), onPressed: busy ? null : onClear);
    final buttons = [
      // The group list opens at the button.
      Builder(
        builder: (anchor) =>
            HmButton(tr('Move to group', 'В группу'), icon: Icons.drive_file_move_outlined, onPressed: busy ? null : () => onMove(anchor)),
      ),
      if (onMerge != null) HmButton(tr('Merge', 'Объединить'), icon: Icons.call_merge, onPressed: busy ? null : onMerge),
      HmButton(tr('Delete', 'Удалить'), variant: HmVariant.red, icon: Icons.delete_outline, onPressed: busy ? null : onDelete),
    ];
    return Container(
      padding: EdgeInsets.symmetric(horizontal: hm.pageX, vertical: 10),
      decoration: const BoxDecoration(
        color: HmColors.surface,
        border: Border(top: BorderSide(color: HmColors.border)),
      ),
      child: hm.mobile
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: text),
                    clear,
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: buttons),
              ],
            )
          : Row(
              children: [
                text,
                const Spacer(),
                for (final b in buttons) ...[b, const SizedBox(width: 8)],
                clear,
              ],
            ),
    );
  }
}

class _TitleCell extends StatelessWidget {
  const _TitleCell({required this.entry, this.group, this.labels, this.server, this.linked = 0, this.account = false});

  final pb.SecretEntry entry;
  final pb.SecretGroup? group;
  final SecretLabels? labels; // null: labels are not shown
  final String? server; // title of the server a password is linked to
  final int linked; // a server: how many passwords are linked to it
  final bool account; // in the 2FA list: a password with its 2FA

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final shown = labels == null ? const <MapEntry<String, String>>[] : (e.labels.entries.toList()..sort((a, b) => a.key.compareTo(b.key)));
    return Row(
      children: [
        Icon(kindIcon(e.kind), size: 16, color: HmColors.accent),
        const SizedBox(width: 10),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(e.title, overflow: TextOverflow.ellipsis, maxLines: 1),
              if (group != null) Text(group!.name, style: HmText.small, overflow: TextOverflow.ellipsis, maxLines: 1),
            ],
          ),
        ),
        for (final l in shown) ...[
          const SizedBox(width: 8),
          Tooltip(
            message: labels!.describe(l.key, l.value),
            child: HmBadge(labels!.valueName(l.key, l.value), tone: HmTone.info, icon: Icons.label_outline),
          ),
        ],
        if (account) ...[const SizedBox(width: 8), HmBadge(tr('account', 'аккаунт'), tone: HmTone.accent, icon: Icons.key_outlined)],
        if (server != null) ...[
          const SizedBox(width: 8),
          Tooltip(
            message: tr('Runs on this server', 'Работает на этом сервере'),
            child: HmBadge(server!, tone: HmTone.info, icon: Icons.dns_outlined),
          ),
        ],
        if (linked > 0) ...[const SizedBox(width: 8), HmBadge(tr('passwords: $linked', 'паролей: $linked'), icon: Icons.key_outlined)],
        if (e.conflictOf.isNotEmpty) ...[const SizedBox(width: 8), HmBadge(tr('conflict', 'конфликт'), tone: HmTone.error)],
      ],
    );
  }
}

/// A password under its expanded server row.
class _LinkedRow extends StatelessWidget {
  const _LinkedRow({required this.entry, required this.codes, required this.onOpen, required this.onCopy, this.onUnlink});

  final pb.SecretEntry entry;
  final TotpCodes? codes;
  final VoidCallback onOpen;
  final VoidCallback onCopy;
  final VoidCallback? onUnlink; // null: read only

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final mobile = Hm.of(context).mobile;
    final title = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onOpen,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Row(
          children: [
            const Icon(Icons.subdirectory_arrow_right, size: 16, color: HmColors.muted),
            const SizedBox(width: 6),
            const Icon(Icons.key_outlined, size: 14, color: HmColors.accent),
            const SizedBox(width: 8),
            Flexible(
              child: Text(e.title, style: HmText.body, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            if (e.username.isNotEmpty) ...[
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  e.username,
                  style: HmText.small.copyWith(color: HmColors.muted),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ],
        ),
      ),
    );
    final code = e.hasTotp && codes != null ? TotpCodeView(codes: codes!, id: e.id) : null;
    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (e.username.isNotEmpty) ...[
          HmActionButton(
            icon: Icons.person_outline,
            label: tr('Copy login', 'Копировать логин'),
            kind: HmAction.neutral,
            onPressed: () => SecretClipboard.copyPlain(e.username, tr('Login', 'Логин')),
          ),
          const SizedBox(width: 6),
        ],
        HmActionButton(
          icon: Icons.copy_outlined,
          label: tr('Copy password', 'Копировать пароль'),
          kind: HmAction.neutral,
          onPressed: onCopy,
        ),
        if (onUnlink != null) ...[
          const SizedBox(width: 6),
          HmActionButton(
            icon: Icons.link_off,
            label: tr('Unlink from the server', 'Отвязать от сервера'),
            kind: HmAction.warning,
            onPressed: onUnlink,
          ),
        ],
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: mobile
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                title,
                if (code != null) ...[const SizedBox(height: 4), Align(alignment: Alignment.centerLeft, child: code)],
                Align(alignment: Alignment.centerRight, child: actions),
              ],
            )
          : Row(
              children: [
                Expanded(child: title),
                if (code != null) ...[const SizedBox(width: 12), code],
                const SizedBox(width: 12),
                actions,
              ],
            ),
    );
  }
}

IconData kindIcon(pb.SecretKind k) => switch (k) {
  pb.SecretKind.SECRET_TOTP => Icons.pin_outlined,
  pb.SecretKind.SECRET_SSH => Icons.terminal,
  pb.SecretKind.SECRET_GPG => Icons.enhanced_encryption_outlined,
  pb.SecretKind.SECRET_WEB3 => Icons.account_balance_wallet_outlined,
  pb.SecretKind.SECRET_SERVER => Icons.dns_outlined,
  pb.SecretKind.SECRET_VPN => Icons.vpn_lock_outlined,
  _ => Icons.key_outlined,
};

class _KindBadge extends StatelessWidget {
  const _KindBadge({required this.entry});

  final pb.SecretEntry entry;

  @override
  Widget build(BuildContext context) => switch (entry.kind) {
    pb.SecretKind.SECRET_SSH => const HmBadge('SSH', tone: HmTone.info),
    pb.SecretKind.SECRET_GPG => const HmBadge('GPG', tone: HmTone.ok),
    pb.SecretKind.SECRET_WEB3 => HmBadge(entry.network == pb.Web3Network.WEB3_SOLANA ? 'SOLANA' : 'EVM', tone: HmTone.accent),
    pb.SecretKind.SECRET_TOTP => const HmBadge('2FA', tone: HmTone.ok),
    pb.SecretKind.SECRET_VPN => HmBadge(entry.vpnBadge, tone: entry.isVpnSubscription ? HmTone.accent : HmTone.info),
    pb.SecretKind.SECRET_SERVER => HmBadge(tr('server', 'сервер'), tone: HmTone.info),
    _ => HmBadge(tr('password', 'пароль')),
  };
}

/// Groups: a card on desktops, a strip of chips on phones.
class _GroupList extends StatelessWidget {
  const _GroupList({
    required this.groups,
    required this.selected,
    required this.showNone,
    required this.count,
    required this.onSelect,
    required this.onAdd,
    required this.horizontal,
    this.scroll,
  });

  final List<pb.SecretGroup> groups;
  final String selected;
  final bool showNone;
  final int Function(String) count;
  final ValueChanged<String> onSelect;
  final VoidCallback? onAdd; // null: no new groups (read only)
  final bool horizontal;

  /// Desktop, in a bounded height: only the groups scroll, the title and
  /// the new-group button stay in view.
  final ScrollController? scroll;

  @override
  Widget build(BuildContext context) {
    final items = <Widget>[
      _GroupTile(
        label: tr('All', 'Все'),
        count: count(_all),
        active: selected == _all,
        compact: horizontal,
        onTap: () => onSelect(_all),
        icon: Icons.apps,
      ),
      for (final g in groups)
        _GroupTile(label: g.name, count: count(g.id), active: selected == g.id, compact: horizontal, group: g, onTap: () => onSelect(g.id)),
      if (showNone)
        _GroupTile(
          label: tr('No group', 'Без группы'),
          count: count(_none),
          active: selected == _none,
          compact: horizontal,
          icon: Icons.inbox_outlined,
          onTap: () => onSelect(_none),
        ),
    ];
    if (horizontal) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final w in items) Padding(padding: const EdgeInsets.only(right: 8), child: w),
            if (onAdd != null)
              HmIconButton(icon: Icons.create_new_folder_outlined, label: tr('New group', 'Новая группа'), onPressed: onAdd!),
          ],
        ),
      );
    }
    final tiles = [for (final w in items) Padding(padding: const EdgeInsets.only(bottom: 4), child: w)];
    return HmCard(
      padding: const EdgeInsets.all(12),
      fill: scroll != null,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(padding: const EdgeInsets.fromLTRB(4, 4, 4, 8), child: HmSectionTitle(tr('Groups', 'Группы'))),
          if (scroll == null)
            ...tiles
          else
            Flexible(
              child: Scrollbar(
                controller: scroll,
                child: SingleChildScrollView(
                  controller: scroll,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: tiles),
                ),
              ),
            ),
          if (onAdd != null) ...[
            const SizedBox(height: 8),
            HmButton(tr('New group', 'Новая группа'), icon: Icons.create_new_folder_outlined, onPressed: onAdd),
          ],
        ],
      ),
    );
  }
}

class _GroupTile extends StatefulWidget {
  const _GroupTile({
    required this.label,
    required this.count,
    required this.active,
    required this.compact,
    required this.onTap,
    this.group,
    this.icon,
  });

  final String label;
  final int count;
  final bool active;
  final bool compact;
  final VoidCallback onTap;
  final pb.SecretGroup? group;
  final IconData? icon;

  @override
  State<_GroupTile> createState() => _GroupTileState();
}

class _GroupTileState extends State<_GroupTile> {
  bool _hot = false;

  @override
  Widget build(BuildContext context) {
    final hm = Hm.of(context);
    final alpha = (widget.active ? 0.08 : 0.0) + (_hot ? 0.10 : 0.0);
    final avatar = widget.group != null
        ? GroupAvatar(group: widget.group!, size: 24)
        : SizedBox.square(dimension: 24, child: Icon(widget.icon, size: 16, color: widget.active ? HmColors.accent : HmColors.muted));
    return Semantics(
      button: true,
      selected: widget.active,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hot = true),
        onExit: (_) => setState(() => _hot = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            constraints: BoxConstraints(minHeight: hm.mobile ? 44 : 36),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: HmColors.tint(HmColors.accent, alpha),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: widget.active
                    ? HmColors.tint(HmColors.accent, HmColors.ring)
                    : (widget.compact ? HmColors.border : Colors.transparent),
              ),
            ),
            child: Row(
              mainAxisSize: widget.compact ? MainAxisSize.min : MainAxisSize.max,
              children: [
                avatar,
                const SizedBox(width: 10),
                if (widget.compact)
                  Text(widget.label, style: HmText.body.copyWith(color: widget.active ? HmColors.accent : HmColors.text))
                else
                  Expanded(
                    child: Text(
                      widget.label,
                      style: HmText.body.copyWith(color: widget.active ? HmColors.accent : HmColors.text),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                const SizedBox(width: 8),
                Text('${widget.count}', style: HmText.small),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A group's picture, or its first letter on a tinted square.
class GroupAvatar extends StatelessWidget {
  const GroupAvatar({super.key, required this.group, this.size = 24});

  final pb.SecretGroup group;
  final double size;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(size / 4);
    if (group.icon.isNotEmpty) {
      return ClipRRect(
        borderRadius: radius,
        child: Image.memory(
          Uint8List.fromList(group.icon),
          width: size,
          height: size,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _letter(radius),
        ),
      );
    }
    return _letter(radius);
  }

  Widget _letter(BorderRadius radius) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: HmColors.tint(HmColors.purple, HmColors.badge),
      borderRadius: radius,
      border: Border.all(color: HmColors.tint(HmColors.purple, HmColors.ring)),
    ),
    child: Text(
      group.name.isEmpty ? '?' : group.name.characters.first.toUpperCase(),
      style: HmText.jb(size * 0.45, weight: 700, color: HmColors.purpleLight),
    ),
  );
}
