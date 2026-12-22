import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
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
import 'group_icons.dart';
import 'secret_util.dart';
import 'secrets_screen.dart' show GroupAvatar;
import 'totp.dart' show formatTotp;
import 'vpn_file.dart';

/// Creates an entry, or edits an opened one ([entry] with its secrets).
/// Returns the saved entry (without secrets), or null. [entries] (the
/// safe's list) offer the SSH keys and jump servers of a server.
Future<pb.SecretEntry?> showSecretEditor(
  BuildContext context, {
  required List<pb.SecretGroup> groups,
  List<pb.SecretEntry> entries = const [],
  SecretLabels? labels,
  pb.SecretEntry? entry,
  String initialGroup = '',
  List<pb.SecretKind> kinds = const [pb.SecretKind.SECRET_PASSWORD],
}) {
  final form = GlobalKey<_EditorState>();
  final saving = ValueNotifier(false);
  return showHmModal<pb.SecretEntry>(
    context,
    title: entry == null
        ? tr('New entry', 'Новая запись')
        : tr('Edit entry', 'Изменить запись'),
    size: HmModalSize.lg,
    dismissible: false,
    body: (_) => _Editor(
      key: form,
      groups: groups,
      entries: entries,
      labels: labels ?? SecretLabels.empty,
      entry: entry,
      initialGroup: initialGroup,
      kinds: kinds,
      saving: saving,
    ),
    actions: (ctx) => [
      HmButton(
        tr('Cancel', 'Отмена'),
        variant: HmVariant.neutral,
        expand: Hm.of(ctx).mobile,
        onPressed: () => Navigator.pop(ctx),
      ),
      ValueListenableBuilder(
        valueListenable: saving,
        builder: (_, busy, _) => HmButton(
          tr('Save', 'Сохранить'),
          variant: HmVariant.primary,
          loading: busy,
          expand: Hm.of(ctx).mobile,
          onPressed: () async {
            final saved = await form.currentState?.save();
            if (saved != null && ctx.mounted) Navigator.pop(ctx, saved);
          },
        ),
      ),
    ],
  );
}

class _Editor extends StatefulWidget {
  const _Editor({
    super.key,
    required this.groups,
    required this.entries,
    required this.labels,
    required this.entry,
    required this.initialGroup,
    required this.kinds,
    required this.saving,
  });

  final List<pb.SecretGroup> groups;
  final List<pb.SecretEntry> entries;
  final SecretLabels labels;
  final pb.SecretEntry? entry;
  final String initialGroup;
  final List<pb.SecretKind> kinds;
  final ValueNotifier<bool> saving;

  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late pb.SecretKind _kind;
  late pb.Web3Network _network;
  late String _group;
  // Labels of apps; sent only when changed here (labelsSet).
  late final Map<String, String> _labels;
  bool _labelsChanged = false;
  final _title = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _url = TextEditingController();
  final _notes = TextEditingController();
  final _privateKey = TextEditingController();
  final _passphrase = TextEditingController();
  final _comment = TextEditingController();
  final _config = TextEditingController(); // VPN
  // A new key: made by the core on save, instead of pasted.
  bool _generate = false;
  pb.KeyAlgorithm _keyAlgorithm = pb.KeyAlgorithm.KEY_ED25519;
  final _gpgName = TextEditingController();
  final _gpgEmail = TextEditingController();
  final _passphraseRepeat = TextEditingController();
  String? _gpgNameError;
  String? _repeatError;
  final _totpSecret = TextEditingController();
  final _recovery = TextEditingController();
  // Server.
  final _folder = TextEditingController();
  final _tags = TextEditingController();
  final _hostKeys = TextEditingController();
  pb.ServerAuth _auth = pb.ServerAuth.SERVER_AUTH_PASSWORD;
  pb.ServerProtocol _protocol = pb.ServerProtocol.SERVER_PROTOCOL_SSH;
  String _sshKeyId = '';
  String _jumpId = '';
  // Password: the server it belongs to, and whether it carries 2FA.
  String _serverId = '';
  bool _withTotp = false;
  String? _hostError;
  String _algorithm = 'SHA1';
  int _digits = 6;
  int _period = 30;
  pb.TotpPreview? _preview;
  String? _totpError;
  Timer? _checkTimer;
  int _checkSeq = 0;

  String? _titleError;
  String? _keyError;
  String? _saveError;
  pb.DerivedKey? _derived;
  Timer? _deriveTimer;
  int _deriveSeq = 0;

  late final CoreCubit _core;

  bool get _isGpg => _kind == pb.SecretKind.SECRET_GPG;
  bool get _isKey =>
      _kind == pb.SecretKind.SECRET_SSH ||
      _isGpg ||
      _kind == pb.SecretKind.SECRET_WEB3;
  bool get _generating => _isKey && _generate && widget.entry == null;
  bool get _hasPassphrase => _kind == pb.SecretKind.SECRET_SSH || _isGpg;
  bool get _isVpn => _kind == pb.SecretKind.SECRET_VPN;
  bool get _isTotp => _kind == pb.SecretKind.SECRET_TOTP;
  bool get _isServer => _kind == pb.SecretKind.SECRET_SERVER;
  bool get _isPassword => _kind == pb.SecretKind.SECRET_PASSWORD;

  /// The 2FA fields are filled: a 2FA entry, or a password with its 2FA.
  bool get _totpOn => _isTotp || _isPassword && _withTotp;
  bool get _isRdp => _protocol == pb.ServerProtocol.SERVER_PROTOCOL_RDP;
  bool get _isUri =>
      _totpSecret.text.trim().toLowerCase().startsWith('otpauth:');

  @override
  void initState() {
    super.initState();
    _core = context.read<CoreCubit>();
    final e = widget.entry;
    _kind = e?.kind ?? widget.kinds.first;
    if (_kind == pb.SecretKind.SECRET_KIND_UNSPECIFIED)
      _kind = pb.SecretKind.SECRET_PASSWORD;
    _network = e?.network == pb.Web3Network.WEB3_SOLANA
        ? pb.Web3Network.WEB3_SOLANA
        : pb.Web3Network.WEB3_EVM;
    _group = e?.groupId ?? widget.initialGroup;
    if (!widget.groups.any((g) => g.id == _group)) _group = '';
    _labels = {...?e?.labels};
    if (e != null) {
      _title.text = e.title;
      _username.text = e.username;
      _password.text = e.password;
      _url.text = e.url;
      _notes.text = e.notes;
      _privateKey.text = e.privateKey;
      _passphrase.text = e.passphrase;
      _comment.text = e.comment;
      _config.text = e.config;
      _totpSecret.text = e.totpSecret;
      _recovery.text = e.recoveryCodes.join('\n');
      if (e.totpAlgorithm.isNotEmpty) _algorithm = e.totpAlgorithm;
      if (e.totpDigits > 0) _digits = e.totpDigits;
      if (e.totpPeriod > 0) _period = e.totpPeriod;
      _serverId = e.serverId;
      _withTotp = e.hasTotp;
      if (e.hasServer()) {
        final sv = e.server;
        _folder.text = sv.folder;
        _tags.text = sv.tags.join(', ');
        _hostKeys.text = sv.hostKeys.join('\n');
        _protocol = sv.protocol;
        if (sv.auth != pb.ServerAuth.SERVER_AUTH_UNSPECIFIED) _auth = sv.auth;
        _sshKeyId = sv.sshKeyId;
        _jumpId = sv.jumpServerId;
      }
      if (_isKey || _isVpn) _derive();
      if (_totpOn) _check();
    }
  }

  @override
  void dispose() {
    _deriveTimer?.cancel();
    _checkTimer?.cancel();
    for (final c in [
      _title,
      _username,
      _password,
      _url,
      _notes,
      _privateKey,
      _passphrase,
      _comment,
      _totpSecret,
      _recovery, //
      _folder,
      _tags,
      _hostKeys,
      _gpgName,
      _gpgEmail,
      _passphraseRepeat,
      _config,
    ]) {
      c.clear();
      c.dispose();
    }
    super.dispose();
  }

  void _deriveSoon() {
    _deriveTimer?.cancel();
    _deriveTimer = Timer(const Duration(milliseconds: 350), _derive);
  }

  /// Asks the core for the public half of the key being typed.
  Future<void> _derive() async {
    final seq = ++_deriveSeq;
    if (_generating || (_isVpn ? _config : _privateKey).text.trim().isEmpty) {
      setState(() {
        _derived = null;
        _keyError = null;
      });
      return;
    }
    try {
      final d = await _core.api.deriveKey(
        pb.DeriveKeyRequest(
          kind: _kind,
          network: _network,
          privateKey: _privateKey.text,
          passphrase: _passphrase.text,
          comment: _comment.text,
          config: _isVpn ? _config.text : null,
        ),
      );
      if (!mounted || seq != _deriveSeq) return;
      setState(() {
        _derived = d;
        _keyError = null;
        if (_isGpg && _title.text.trim().isEmpty) _title.text = d.userId;
      });
    } catch (e) {
      if (!mounted || seq != _deriveSeq) return;
      setState(() {
        _derived = null;
        _keyError = errorText(e);
      });
    }
  }

  void _checkSoon() {
    _checkTimer?.cancel();
    _checkTimer = Timer(const Duration(milliseconds: 300), _check);
  }

  /// Asks the core to read the TOTP secret (or otpauth:// URI) and the
  /// pasted recovery codes: shows the current code to compare with the
  /// site and the codes as they will be saved.
  Future<void> _check() async {
    final seq = ++_checkSeq;
    try {
      final p = await _core.api.checkTotp(
        pb.CheckTotpRequest(
          secret: _totpSecret.text,
          algorithm: _algorithm,
          digits: _digits,
          period: _period,
          recoveryText: _recovery.text,
        ),
      );
      if (!mounted || seq != _checkSeq) return;
      setState(() {
        _preview = p;
        _totpError = p.error.isEmpty ? null : p.error;
        if (p.error.isEmpty && p.code.isNotEmpty && _isUri) {
          _algorithm = p.algorithm;
          _digits = p.digits;
          _period = p.period;
          if (_title.text.trim().isEmpty)
            _title.text = p.issuer.isNotEmpty ? p.issuer : p.account;
          if (_username.text.trim().isEmpty) _username.text = p.account;
        }
      });
    } catch (e) {
      if (!mounted || seq != _checkSeq) return;
      setState(() => _totpError = errorText(e));
    }
  }

  Future<pb.SecretEntry?> save() async {
    setState(() {
      // A server without a title is named after its host.
      _titleError = _title.text.trim().isEmpty && !_isServer
          ? tr('Enter a title', 'Введите название')
          : null;
      _hostError = _isServer && _url.text.trim().isEmpty
          ? tr('Enter the host', 'Введите хост')
          : null;
      _saveError = null;
    });
    if (_hostError != null) return null;
    if (_totpOn && _totpSecret.text.trim().isEmpty) {
      setState(
        () => _totpError = tr(
          'Paste the secret key or the otpauth:// link',
          'Вставьте секретный ключ или ссылку otpauth://',
        ),
      );
      return null;
    }
    if (_titleError != null) return null;
    if (_generating) {
      setState(() {
        _gpgNameError =
            _isGpg &&
                _gpgName.text.trim().isEmpty &&
                _gpgEmail.text.trim().isEmpty
            ? tr('Enter a name or an email', 'Введите имя или email')
            : null;
        _repeatError =
            _hasPassphrase && _passphrase.text != _passphraseRepeat.text
            ? tr('The passphrases differ', 'Пароли не совпадают')
            : null;
      });
      if (_gpgNameError != null || _repeatError != null) return null;
    }
    if (_isKey && !_generating && _privateKey.text.trim().isEmpty) {
      setState(
        () =>
            _keyError = tr('Paste the private key', 'Вставьте приватный ключ'),
      );
      return null;
    }
    if (_isVpn && _config.text.trim().isEmpty) {
      setState(
        () => _keyError = tr(
          'Choose the file or paste its text',
          'Выберите файл или вставьте его текст',
        ),
      );
      return null;
    }
    final req = pb.SecretEntry(
      id: widget.entry?.id,
      version: widget.entry?.version,
      kind: _kind,
      title: _title.text.trim(),
      groupId: _group,
      username:
          _kind == pb.SecretKind.SECRET_PASSWORD ||
              _isTotp ||
              _isServer ||
              _isVpn
          ? _username.text.trim()
          : '',
      url: _url.text.trim(),
      notes: _notes.text,
      password:
          _kind == pb.SecretKind.SECRET_PASSWORD ||
              _isVpn ||
              (_isServer &&
                  (_isRdp || _auth == pb.ServerAuth.SERVER_AUTH_PASSWORD))
          ? _password.text
          : '',
      privateKey: _isKey && !_generating ? _privateKey.text.trim() : '',
      passphrase: _hasPassphrase ? _passphrase.text : '',
      config: _isVpn ? _config.text : null,
      generate: _generating
          ? pb.GenerateKey(
              algorithm: _hasPassphrase ? _keyAlgorithm : null,
              name: _isGpg ? _gpgName.text.trim() : null,
              email: _isGpg ? _gpgEmail.text.trim() : null,
            )
          : null,
      comment: _kind == pb.SecretKind.SECRET_SSH ? _comment.text.trim() : '',
      network: _kind == pb.SecretKind.SECRET_WEB3 ? _network : null,
      totpSecret: _totpOn ? _totpSecret.text.trim() : null,
      totpAlgorithm: _totpOn ? _algorithm : null,
      totpDigits: _totpOn ? _digits : null,
      totpPeriod: _totpOn ? _period : null,
      recoveryCodes: _totpOn && _recovery.text.trim().isNotEmpty
          ? [_recovery.text]
          : null,
      // A password always says what it has: switching 2FA off or
      // choosing no server removes them.
      totpSet: _isPassword ? true : null,
      serverId: _isPassword ? _serverId : null,
      serverSet: _isPassword ? true : null,
      server: _isServer
          ? pb.SecretServer(
              folder: _folder.text.trim(),
              protocol: _protocol,
              auth: _isRdp ? pb.ServerAuth.SERVER_AUTH_PASSWORD : _auth,
              sshKeyId: !_isRdp && _auth == pb.ServerAuth.SERVER_AUTH_SSH_KEY
                  ? _sshKeyId
                  : '',
              jumpServerId: _jumpId,
              tags: _tags.text
                  .split(',')
                  .map((t) => t.trim())
                  .where((t) => t.isNotEmpty),
              hostKeys: _hostKeys.text
                  .split('\n')
                  .map((k) => k.trim())
                  .where((k) => k.isNotEmpty),
            )
          : null,
      labels: _labelsChanged ? _labels.entries : null,
      labelsSet: _labelsChanged ? true : null,
    );
    widget.saving.value = true;
    try {
      final saved = await _core.api.putSecret(req);
      Toasts.success(tr('Saved', 'Сохранено'), saved.title);
      return saved;
    } catch (e) {
      if (mounted) setState(() => _saveError = errorText(e));
      return null;
    } finally {
      req.clear();
      widget.saving.value = false;
    }
  }

  /// One select per label an app named (or the entry carries): which
  /// profile of the browser, for example, sees this login.
  List<Widget> _labelFields(Widget gap) => [
    for (final key in widget.labels.keys([?widget.entry])) ...[
      HmSelect<String>(
        label: widget.labels.keyName(key),
        options: {
          '': tr('No label', 'Без метки'),
          ...widget.labels.values(key),
          if ((_labels[key] ?? '').isNotEmpty &&
              !widget.labels.values(key).containsKey(_labels[key]))
            _labels[key]!: widget.labels.valueName(key, _labels[key]!),
        },
        value: _labels[key] ?? '',
        hint: tr(
          'An app sorts its logins by it: a login without one is not shown there.',
          'По ней приложение раскладывает свои логины: без метки логин там не виден.',
        ),
        onChanged: (v) => setState(() {
          if (v.isEmpty) {
            _labels.remove(key);
          } else {
            _labels[key] = v;
          }
          _labelsChanged = true;
        }),
      ),
      gap,
    ],
  ];

  List<Widget> _serverFields(Widget gap) {
    final keys = {
      for (final k in widget.entries.where(
        (x) => x.kind == pb.SecretKind.SECRET_SSH,
      ))
        k.id: k.title,
    };
    final servers = {
      for (final x in widget.entries.where(
        (x) =>
            x.kind == pb.SecretKind.SECRET_SERVER && x.id != widget.entry?.id,
      ))
        x.id: x.title,
    };
    // An id the list does not have (deleted, or not loaded) stays as it is.
    if (_sshKeyId.isNotEmpty && !keys.containsKey(_sshKeyId))
      keys[_sshKeyId] = tr('(missing key)', '(ключа нет)');
    if (_jumpId.isNotEmpty && !servers.containsKey(_jumpId))
      servers[_jumpId] = tr('(missing server)', '(сервера нет)');
    return [
      HmSegmented<pb.ServerProtocol>(
        options: const {
          pb.ServerProtocol.SERVER_PROTOCOL_SSH: 'SSH',
          pb.ServerProtocol.SERVER_PROTOCOL_RDP: 'RDP',
        },
        value: _protocol,
        onChanged: (p) => setState(() => _protocol = p),
      ),
      gap,
      HmTextField(
        label: tr('Host', 'Хост'),
        required: true,
        controller: _url,
        identifier: true,
        error: _hostError,
        placeholder: _isRdp ? 'win.example.com' : 'db.example.com:22',
        hint: _isRdp
            ? tr(
                'Name or IP, with :port when it is not 3389',
                'Имя или IP, с :порт, если он не 3389',
              )
            : tr(
                'Name or IP, with :port when it is not 22',
                'Имя или IP, с :порт, если он не 22',
              ),
      ),
      gap,
      HmTextField(
        label: tr('User', 'Пользователь'),
        controller: _username,
        identifier: true,
        placeholder: _isRdp ? r'DOMAIN\user' : 'root',
      ),
      gap,
      if (_isRdp) ...[
        HmTextField(
          label: tr('Password', 'Пароль'),
          controller: _password,
          password: true,
        ),
        gap,
      ] else
        HmSegmented<pb.ServerAuth>(
          options: {
            pb.ServerAuth.SERVER_AUTH_PASSWORD: tr('Password', 'Пароль'),
            pb.ServerAuth.SERVER_AUTH_SSH_KEY: tr('SSH key', 'SSH-ключ'),
            pb.ServerAuth.SERVER_AUTH_AGENT: 'ssh-agent',
          },
          value: _auth,
          onChanged: (a) => setState(() => _auth = a),
        ),
      if (!_isRdp) gap,
      if (!_isRdp && _auth == pb.ServerAuth.SERVER_AUTH_PASSWORD) ...[
        HmTextField(
          label: tr('Password', 'Пароль'),
          controller: _password,
          password: true,
        ),
        gap,
      ],
      if (!_isRdp && _auth == pb.ServerAuth.SERVER_AUTH_SSH_KEY) ...[
        HmSelect<String>(
          label: tr('SSH key', 'SSH-ключ'),
          options: {
            '': tr('Ask when connecting', 'Спросить при подключении'),
            ...keys,
          },
          value: _sshKeyId,
          onChanged: (v) => setState(() => _sshKeyId = v),
        ),
        gap,
      ],
      HmSelect<String>(
        label: tr('Connect through', 'Подключаться через'),
        options: {'': tr('Directly', 'Напрямую'), ...servers},
        value: _jumpId,
        onChanged: (v) => setState(() => _jumpId = v),
      ),
      gap,
      HmTextField(
        label: tr('Folder', 'Папка'),
        controller: _folder,
        placeholder: 'prod/eu',
        hint: tr(
          'Shown as folders in Postern and Cellar; "/" nests',
          'Папки в Postern и Cellar; «/» — вложенность',
        ),
      ),
      gap,
      HmTextField(
        label: tr('Tags', 'Теги'),
        controller: _tags,
        placeholder: 'postgres, prod',
        hint: tr('Separated by commas', 'Через запятую'),
      ),
      gap,
      HmTextField(
        label: _isRdp
            ? tr('Trusted certificates', 'Доверенные сертификаты')
            : tr('Trusted host keys', 'Доверенные ключи хоста'),
        controller: _hostKeys,
        identifier: true,
        lines: 3,
        hint: _isRdp
            ? tr(
                'One per line, "x509 SHA256:…". Apps add the certificate they trusted on first connect.',
                'По одному в строке, «x509 SHA256:…». Приложения добавляют сертификат, которому доверились при первом подключении.',
              )
            : tr(
                'One per line, as in known_hosts without the host name. Apps add the key they trusted on first connect.',
                'По одному в строке, как в known_hosts без имени хоста. Приложения добавляют ключ, которому доверились при первом подключении.',
              ),
      ),
      gap,
    ];
  }

  /// Reads an .ovpn file into the form; it is checked by the core.
  Future<void> _pickConfig() async {
    try {
      final r = await FilePicker.platform.pickFiles(
        withData: true,
        dialogTitle: tr('VPN configuration', 'Конфигурация VPN'),
      );
      final f = r?.files.firstOrNull;
      if (f == null || !mounted) return;
      if (f.size > maxVpnConfig) {
        setState(
          () => _keyError = tr(
            'The file is larger than 64 KiB',
            'Файл больше 64 КиБ',
          ),
        );
        return;
      }
      final text = utf8.decode(f.bytes!);
      setState(() {
        _config.text = text;
        if (_title.text.trim().isEmpty) {
          _title.text = f.name.replaceFirst(
            RegExp(r'\.(ovpn|conf|vpn)$', caseSensitive: false),
            '',
          );
        }
      });
      await _derive();
    } catch (_) {
      if (mounted)
        setState(
          () => _keyError = tr(
            'The file cannot be read',
            'Файл не удалось прочитать',
          ),
        );
    }
  }

  List<Widget> _vpnFields(Widget gap) => [
    Align(
      alignment: Alignment.centerLeft,
      child: HmButton(
        tr('Choose file', 'Выбрать файл'),
        small: true,
        icon: Icons.upload_file_outlined,
        onPressed: _pickConfig,
      ),
    ),
    gap,
    HmTextField(
      label: tr('Configuration or key', 'Конфигурация или ключ'),
      required: true,
      controller: _config,
      identifier: true,
      lines: 8,
      error: _keyError,
      placeholder: 'client\nremote vpn.example.com 1194',
      hint: tr(
        'Text of an .ovpn or .conf file (OpenVPN, AmneziaWG, WireGuard), or a vpn:// key of AmneziaVPN, also a paid one',
        'Текст файла .ovpn или .conf (OpenVPN, AmneziaWG, WireGuard) или ключ vpn:// от AmneziaVPN, в том числе платный',
      ),
      onChanged: (_) => _deriveSoon(),
    ),
    gap,
    if (_derived != null) ...[
      HmCard(
        recessed: true,
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            HmField(
              tr('Protocol', 'Протокол'),
              Text(vpnTypeLabel(_derived!.keyType)),
            ),
            if (_derived!.userId.isNotEmpty)
              HmField(tr('About', 'О ключе'), SelectableText(_derived!.userId)),
            if (_derived!.address.isNotEmpty)
              HmField(
                tr('Address', 'Адрес'),
                SelectableText(_derived!.address),
              ),
          ],
        ),
      ),
      gap,
    ],
    HmTextField(
      label: tr('Login', 'Логин'),
      controller: _username,
      identifier: true,
    ),
    gap,
    HmTextField(
      label: tr('Password', 'Пароль'),
      controller: _password,
      password: true,
      hint: tr(
        'Only if the VPN asks for a login',
        'Только если VPN требует логин',
      ),
    ),
    gap,
  ];

  /// What a key is generated from, in place of the pasted private key.
  List<Widget> _generateFields(Widget gap) => [
    if (_isGpg) ...[
      HmTextField(
        label: tr('Name', 'Имя'),
        controller: _gpgName,
        error: _gpgNameError,
        placeholder: 'Ann Lee',
      ),
      gap,
      HmTextField(
        label: 'Email',
        controller: _gpgEmail,
        identifier: true,
        placeholder: 'ann@example.com',
      ),
      gap,
    ],
    if (_hasPassphrase) ...[
      HmSelect<pb.KeyAlgorithm>(
        label: tr('Algorithm', 'Алгоритм'),
        options: const {
          pb.KeyAlgorithm.KEY_ED25519: 'Ed25519',
          pb.KeyAlgorithm.KEY_RSA4096: 'RSA 4096',
        },
        value: _keyAlgorithm,
        hint: tr(
          'RSA only for old systems; it takes a few seconds',
          'RSA — только для старых систем, занимает несколько секунд',
        ),
        onChanged: (a) => setState(() => _keyAlgorithm = a),
      ),
      gap,
      HmTextField(
        label: tr('Passphrase', 'Пароль ключа'),
        controller: _passphrase,
        password: true,
        hint: tr(
          'Optional: encrypts the key, kept in the safe',
          'Необязательно: шифрует ключ, хранится в сейфе',
        ),
      ),
      gap,
      HmTextField(
        label: tr('Repeat the passphrase', 'Повторите пароль ключа'),
        controller: _passphraseRepeat,
        password: true,
        error: _repeatError,
      ),
      gap,
    ],
    HmBanner(
      tr('The key is made when you save.', 'Ключ будет создан при сохранении.'),
      tone: HmTone.info,
    ),
    gap,
  ];

  /// A password's server and 2FA: an account.
  List<Widget> _accountFields(Widget gap) {
    final servers = {
      for (final e in widget.entries)
        if (e.kind == pb.SecretKind.SECRET_SERVER) e.id: e.title,
    };
    if (_serverId.isNotEmpty && !servers.containsKey(_serverId)) {
      servers[_serverId] = tr('(missing server)', '(сервера нет)');
    }
    return [
      if (servers.isNotEmpty) ...[
        HmSelect<String>(
          label: tr('Server', 'Сервер'),
          hint: tr(
            'The server this service runs on: the password is shown under it',
            'Сервер, на котором работает этот сервис: пароль показывается под ним',
          ),
          options: {'': tr('None', 'Нет'), ...servers},
          value: _serverId,
          onChanged: (v) => setState(() => _serverId = v),
        ),
        gap,
      ],
      HmToggleRow(
        label: tr('Two-factor codes (2FA)', 'Двухфакторные коды (2FA)'),
        hint: tr(
          'Keep the 2FA of this login with its password',
          'Хранить 2FA этого входа вместе с паролем',
        ),
        value: _withTotp,
        onChanged: (v) {
          setState(() => _withTotp = v);
          if (v) _checkSoon();
        },
      ),
      gap,
      if (_withTotp) ..._totpFields(gap, account: false),
    ];
  }

  List<Widget> _totpFields(Widget gap, {bool account = true}) {
    final p = _preview;
    final codes = p?.recoveryCodes ?? const <String>[];
    void param(VoidCallback f) {
      setState(f);
      _checkSoon();
    }

    return [
      if (account) ...[
        HmTextField(
          label: tr('Account', 'Аккаунт'),
          controller: _username,
          identifier: true,
          placeholder: 'user@example.com',
        ),
        gap,
      ],
      HmTextField(
        label: tr('Secret key', 'Секретный ключ'),
        required: true,
        controller: _totpSecret,
        password: true,
        identifier: true,
        error: _totpError,
        hint: tr(
          'The key shown next to the QR code (base32), or the otpauth:// link',
          'Ключ, который показывают рядом с QR-кодом (base32), или ссылка otpauth://',
        ),
        onChanged: (_) {
          setState(() {});
          _checkSoon();
        },
      ),
      gap,
      if (!_isUri) ...[
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            SizedBox(
              width: 150,
              child: HmSelect<String>(
                label: tr('Algorithm', 'Алгоритм'),
                options: const {
                  'SHA1': 'SHA1',
                  'SHA256': 'SHA256',
                  'SHA512': 'SHA512',
                },
                value: _algorithm,
                onChanged: (v) => param(() => _algorithm = v),
              ),
            ),
            SizedBox(
              width: 120,
              child: HmSelect<int>(
                label: tr('Digits', 'Цифр'),
                options: const {6: '6', 7: '7', 8: '8'},
                value: _digits,
                onChanged: (v) => param(() => _digits = v),
              ),
            ),
            SizedBox(
              width: 120,
              child: HmSelect<int>(
                label: tr('Period', 'Период'),
                options: {
                  for (final s in {30, 60, _period}) s: tr('$s s', '$s с'),
                },
                value: _period,
                onChanged: (v) => param(() => _period = v),
              ),
            ),
          ],
        ),
        gap,
      ],
      if (p != null && p.code.isNotEmpty) ...[
        HmCard(
          recessed: true,
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              HmField(
                tr('Code now', 'Код сейчас'),
                Text(formatTotp(p.code), style: HmText.jb(15, weight: 700)),
              ),
              HmField(
                tr('Parameters', 'Параметры'),
                Text(
                  '${p.algorithm} · ${p.digits} · ${tr('${p.period} s', '${p.period} с')}',
                ),
              ),
              Text(
                tr(
                  'It should match the code the site asks for.',
                  'Он должен совпасть с кодом, который ждёт сайт.',
                ),
                style: HmText.small.copyWith(color: HmColors.muted),
              ),
            ],
          ),
        ),
        gap,
      ],
      HmTextField(
        label: 'URL',
        controller: _url,
        identifier: true,
        keyboard: TextInputType.url,
      ),
      gap,
      HmTextField(
        label: tr('Recovery codes', 'Коды восстановления'),
        controller: _recovery,
        identifier: true,
        lines: 6,
        hint: tr(
          'Paste the list as the site gives it: the codes are picked out of it. A used code is removed from the card.',
          'Вставьте список как есть, коды будут выделены из него. Использованный код удаляется в карточке.',
        ),
        onChanged: (_) => _checkSoon(),
      ),
      if (codes.isNotEmpty) ...[
        const SizedBox(height: 8),
        Text(
          tr('Recognized: ${codes.length}', 'Распознано: ${codes.length}'),
          style: HmText.small,
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 16,
          runSpacing: 4,
          children: [for (final c in codes) Text(c, style: HmText.jb(12))],
        ),
      ],
      gap,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final hm = Hm.of(context);
    final gap = SizedBox(height: hm.gapSm);
    final d = _derived;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.entry == null && widget.kinds.length > 1) ...[
          HmSegmented<pb.SecretKind>(
            options: {for (final k in widget.kinds) k: k.label},
            value: _kind,
            onChanged: (k) {
              setState(() {
                _kind = k;
                _derived = null;
                _keyError = null;
              });
              if (_isKey) _derive();
            },
          ),
          gap,
        ],
        if (_isKey && widget.entry == null) ...[
          HmSegmented<bool>(
            options: {
              false: tr('Existing key', 'Готовый ключ'),
              true: tr('Generate', 'Сгенерировать'),
            },
            value: _generate,
            onChanged: (g) {
              setState(() {
                _generate = g;
                _keyError = null;
              });
              _derive();
            },
          ),
          gap,
        ],
        HmTextField(
          label: tr('Title', 'Название'),
          required: !_isServer,
          autofocus: widget.entry == null,
          controller: _title,
          error: _titleError,
        ),
        gap,
        HmSelect<String>(
          label: tr('Group', 'Группа'),
          options: {
            '': tr('No group', 'Без группы'),
            for (final g in widget.groups) g.id: g.name,
          },
          value: _group,
          onChanged: (v) => setState(() => _group = v),
        ),
        gap,
        if (_kind == pb.SecretKind.SECRET_PASSWORD) ...[
          HmTextField(
            label: tr('Login', 'Логин'),
            controller: _username,
            identifier: true,
          ),
          gap,
          HmTextField(
            label: tr('Password', 'Пароль'),
            controller: _password,
            password: true,
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: HmButton(
              tr('Generate', 'Сгенерировать'),
              small: true,
              icon: Icons.casino_outlined,
              onPressed: () =>
                  setState(() => _password.text = generatePassword()),
            ),
          ),
          gap,
          HmTextField(
            label: 'URL',
            controller: _url,
            identifier: true,
            keyboard: TextInputType.url,
          ),
          gap,
          ..._accountFields(gap),
          ..._labelFields(gap),
        ],
        if (_kind == pb.SecretKind.SECRET_WEB3) ...[
          HmSegmented<pb.Web3Network>(
            options: {
              for (final n in [
                pb.Web3Network.WEB3_EVM,
                pb.Web3Network.WEB3_SOLANA,
              ])
                n: n.label,
            },
            value: _network,
            onChanged: (n) {
              setState(() => _network = n);
              _derive();
            },
          ),
          gap,
          if (_generating)
            ..._generateFields(gap)
          else ...[
            HmTextField(
              label: tr('Private key', 'Приватный ключ'),
              required: true,
              controller: _privateKey,
              password: true,
              identifier: true,
              error: _keyError,
              hint: _network == pb.Web3Network.WEB3_SOLANA
                  ? tr(
                      'Base58 keypair, keypair JSON array or 32-byte seed',
                      'Base58-пара ключей, JSON-массив keypair или 32-байтный seed',
                    )
                  : tr(
                      '64 hex digits, with or without 0x',
                      '64 hex-символа, с 0x или без',
                    ),
              onChanged: (_) => _deriveSoon(),
            ),
            gap,
          ],
        ],
        if (_kind == pb.SecretKind.SECRET_SSH) ...[
          if (_generating)
            ..._generateFields(gap)
          else ...[
            HmTextField(
              label: tr('Private key', 'Приватный ключ'),
              required: true,
              controller: _privateKey,
              identifier: true,
              lines: 6,
              error: _keyError,
              placeholder: '-----BEGIN OPENSSH PRIVATE KEY-----',
              hint: tr(
                'OpenSSH or PEM; the public key is computed from it',
                'OpenSSH или PEM; публичный ключ вычисляется из него',
              ),
              onChanged: (_) => _deriveSoon(),
            ),
            gap,
            HmTextField(
              label: tr('Passphrase', 'Пароль ключа'),
              controller: _passphrase,
              password: true,
              hint: tr(
                'Only if the key is encrypted',
                'Только если ключ зашифрован',
              ),
              onChanged: (_) => _deriveSoon(),
            ),
            gap,
          ],
          HmTextField(
            label: tr('Comment', 'Комментарий'),
            controller: _comment,
            identifier: true,
            placeholder: 'user@host',
            onChanged: (_) => _deriveSoon(),
          ),
          gap,
          HmTextField(
            label: tr('Host / URL', 'Хост / URL'),
            controller: _url,
            identifier: true,
          ),
          gap,
        ],
        if (_isGpg && _generating) ..._generateFields(gap),
        if (_isGpg && !_generating) ...[
          HmTextField(
            label: tr('Private key', 'Приватный ключ'),
            required: true,
            controller: _privateKey,
            identifier: true,
            lines: 6,
            error: _keyError,
            placeholder: '-----BEGIN PGP PRIVATE KEY BLOCK-----',
            hint: tr(
              'Output of gpg --armor --export-secret-keys KEY, one key',
              'Вывод gpg --armor --export-secret-keys КЛЮЧ, один ключ',
            ),
            onChanged: (_) => _deriveSoon(),
          ),
          gap,
          HmTextField(
            label: tr('Passphrase', 'Пароль ключа'),
            controller: _passphrase,
            password: true,
            hint: tr(
              'Optional: kept in the safe and checked against the key',
              'Необязательно: хранится в сейфе и сверяется с ключом',
            ),
            onChanged: (_) => _deriveSoon(),
          ),
          gap,
        ],
        if (_isVpn) ..._vpnFields(gap),
        if (_isServer) ..._serverFields(gap),
        if (_isTotp) ..._totpFields(gap),
        if (_isKey && d != null) ...[
          _Derived(kind: _kind, key: ValueKey(d.publicKey), derived: d),
          gap,
        ],
        HmTextField(
          label: tr('Notes', 'Описание'),
          controller: _notes,
          lines: 4,
          hint: tr('Encrypted like the password', 'Шифруется, как и пароль'),
        ),
        if (_saveError != null) ...[
          gap,
          HmBanner(_saveError!, tone: HmTone.error),
        ],
      ],
    );
  }
}

/// The public half the core computed, shown while the key is typed.
class _Derived extends StatelessWidget {
  const _Derived({super.key, required this.kind, required this.derived});

  final pb.SecretKind kind;
  final pb.DerivedKey derived;

  @override
  Widget build(BuildContext context) => HmCard(
    recessed: true,
    padding: const EdgeInsets.all(12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HmField(tr('Key type', 'Тип ключа'), Text(derived.keyType)),
        if (kind != pb.SecretKind.SECRET_WEB3) ...[
          if (derived.userId.isNotEmpty)
            HmField(tr('User ID', 'Владелец'), SelectableText(derived.userId)),
          HmField(
            tr('Fingerprint', 'Отпечаток'),
            SelectableText(derived.fingerprint),
          ),
          if (kind == pb.SecretKind.SECRET_SSH)
            HmField(
              tr('Public key', 'Публичный ключ'),
              SelectableText(derived.publicKey, style: HmText.jb(11)),
            ),
        ] else ...[
          HmField(tr('Address', 'Адрес'), SelectableText(derived.address)),
          if (derived.publicKey != derived.address)
            HmField(
              tr('Public key', 'Публичный ключ'),
              SelectableText(derived.publicKey, style: HmText.jb(11)),
            ),
        ],
      ],
    ),
  );
}

/// Creates or edits a group. Returns the saved group, a group with an
/// empty id when it was deleted, or null.
Future<pb.SecretGroup?> showGroupEditor(
  BuildContext context, {
  pb.SecretGroup? group,
  int entries = 0,
}) {
  final form = GlobalKey<_GroupFormState>();
  final saving = ValueNotifier(false);
  return showHmModal<pb.SecretGroup>(
    context,
    title: group == null
        ? tr('New group', 'Новая группа')
        : tr('Edit group', 'Изменить группу'),
    size: HmModalSize.sm,
    body: (_) =>
        _GroupForm(key: form, group: group, entries: entries, saving: saving),
    actions: (ctx) => [
      HmButton(
        tr('Cancel', 'Отмена'),
        variant: HmVariant.neutral,
        expand: Hm.of(ctx).mobile,
        onPressed: () => Navigator.pop(ctx),
      ),
      ValueListenableBuilder(
        valueListenable: saving,
        builder: (_, busy, _) => HmButton(
          group == null ? tr('Create', 'Создать') : tr('Save', 'Сохранить'),
          variant: HmVariant.primary,
          loading: busy,
          expand: Hm.of(ctx).mobile,
          onPressed: () async {
            final saved = await form.currentState?.save();
            if (saved != null && ctx.mounted) Navigator.pop(ctx, saved);
          },
        ),
      ),
    ],
  );
}

class _GroupForm extends StatefulWidget {
  const _GroupForm({
    super.key,
    required this.group,
    required this.entries,
    required this.saving,
  });

  final pb.SecretGroup? group;
  final int entries;
  final ValueNotifier<bool> saving;

  @override
  State<_GroupForm> createState() => _GroupFormState();
}

class _GroupFormState extends State<_GroupForm> {
  late final _name = TextEditingController(text: widget.group?.name ?? '');
  late Uint8List _icon = Uint8List.fromList(widget.group?.icon ?? const []);
  String? _error;
  bool _picking = false;

  late final CoreCubit _core;

  @override
  void initState() {
    super.initState();
    _core = context.read<CoreCubit>();
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _choose() async {
    final c = await pickGroupIcon(context);
    if (c == null) return;
    try {
      final icon = await renderGroupIcon(c.preset.icon, c.color);
      if (!mounted) return;
      setState(() {
        _icon = icon;
        if (_name.text.trim().isEmpty) _name.text = c.preset.label;
      });
    } catch (e) {
      Toasts.error(
        tr('Could not use this picture', 'Не удалось взять картинку'),
        '$e',
      );
    }
  }

  Future<void> _pick() async {
    setState(() => _picking = true);
    try {
      final r = await FilePicker.platform.pickFiles(
        type: FileType.image,
        withData: true,
        dialogTitle: tr('Group picture', 'Картинка группы'),
      );
      final bytes = r?.files.firstOrNull?.bytes;
      if (bytes == null) return;
      final icon = await groupIcon(bytes);
      if (mounted) setState(() => _icon = icon);
    } catch (e) {
      Toasts.error(
        tr('Could not use this picture', 'Не удалось взять картинку'),
        '$e',
      );
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<pb.SecretGroup?> save() async {
    if (_name.text.trim().isEmpty) {
      setState(() => _error = tr('Enter a name', 'Введите имя'));
      return null;
    }
    widget.saving.value = true;
    try {
      final g = await _core.api.putSecretGroup(
        pb.SecretGroup(
          id: widget.group?.id,
          name: _name.text.trim(),
          icon: _icon,
        ),
      );
      Toasts.success(tr('Group saved', 'Группа сохранена'), g.name);
      return g;
    } catch (e) {
      if (mounted) setState(() => _error = errorText(e));
      return null;
    } finally {
      widget.saving.value = false;
    }
  }

  Future<void> _delete() async {
    final g = widget.group!;
    final ok = await confirm(
      context,
      title: tr('Delete group?', 'Удалить группу?'),
      message: widget.entries == 0
          ? tr(
              '“${g.name}” will be deleted on all devices.',
              '«${g.name}» будет удалена на всех устройствах.',
            )
          : tr(
              '“${g.name}” will be deleted on all devices. Its ${widget.entries} entries stay, without a group.',
              '«${g.name}» будет удалена на всех устройствах. Записи (${widget.entries}) останутся, без группы.',
            ),
      action: tr('Delete', 'Удалить'),
      destructive: true,
    );
    if (!ok) return;
    try {
      await _core.api.deleteSecretGroup(pb.IdRequest(id: g.id));
      Toasts.success(tr('Group deleted', 'Группа удалена'));
      if (mounted) Navigator.pop(context, pb.SecretGroup());
    } catch (e) {
      Toasts.error(tr('Could not delete', 'Не удалось удалить'), errorText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final hm = Hm.of(context);
    final preview = pb.SecretGroup(name: _name.text, icon: _icon);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HmTextField(
          label: tr('Name', 'Имя'),
          required: true,
          autofocus: widget.group == null,
          controller: _name,
          error: _error,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) async {
            final saved = await save();
            if (saved != null && context.mounted) Navigator.pop(context, saved);
          },
        ),
        SizedBox(height: hm.gapSm),
        HmFormField(
          label: tr('Picture', 'Картинка'),
          hint: tr(
            'From the gallery, or a file scaled down to 128 px',
            'Из галереи или файл, уменьшается до 128 px',
          ),
          child: Row(
            children: [
              GroupAvatar(group: preview, size: 48),
              const SizedBox(width: 12),
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    HmButton(
                      tr('Choose…', 'Выбрать…'),
                      small: true,
                      icon: Icons.apps,
                      onPressed: _choose,
                    ),
                    HmButton(
                      tr('From file…', 'С диска…'),
                      small: true,
                      variant: HmVariant.neutral,
                      icon: Icons.upload_file_outlined,
                      loading: _picking,
                      onPressed: _pick,
                    ),
                    if (_icon.isNotEmpty)
                      HmButton(
                        tr('Remove', 'Убрать'),
                        small: true,
                        variant: HmVariant.neutral,
                        onPressed: () => setState(() => _icon = Uint8List(0)),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (widget.group != null) ...[
          SizedBox(height: hm.gapMd),
          Align(
            alignment: Alignment.centerLeft,
            child: HmButton(
              tr('Delete group', 'Удалить группу'),
              small: true,
              variant: HmVariant.red,
              icon: Icons.delete_outline,
              onPressed: _delete,
            ),
          ),
        ],
        if (_picking)
          Text(
            tr('Reading the picture…', 'Чтение картинки…'),
            style: HmText.small.copyWith(color: HmColors.muted),
          ),
      ],
    );
  }
}
