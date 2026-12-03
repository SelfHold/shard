// This is a generated file - do not edit.
//
// Generated from shard.proto.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:core' as $core;

import 'package:protobuf/protobuf.dart' as $pb;

class SecretKind extends $pb.ProtobufEnum {
  static const SecretKind SECRET_KIND_UNSPECIFIED =
      SecretKind._(0, _omitEnumNames ? '' : 'SECRET_KIND_UNSPECIFIED');
  static const SecretKind SECRET_PASSWORD =
      SecretKind._(1, _omitEnumNames ? '' : 'SECRET_PASSWORD');
  static const SecretKind SECRET_SSH =
      SecretKind._(2, _omitEnumNames ? '' : 'SECRET_SSH');
  static const SecretKind SECRET_WEB3 =
      SecretKind._(3, _omitEnumNames ? '' : 'SECRET_WEB3');
  static const SecretKind SECRET_TOTP =
      SecretKind._(4, _omitEnumNames ? '' : 'SECRET_TOTP');

  /// A server reached over SSH (Connector API scope "servers"): url is
  /// host[:port], username the login user, password the SSH password.
  static const SecretKind SECRET_SERVER =
      SecretKind._(5, _omitEnumNames ? '' : 'SECRET_SERVER');
  static const SecretKind SECRET_GPG =
      SecretKind._(6, _omitEnumNames ? '' : 'SECRET_GPG');

  /// A VPN client configuration: config holds it. key_type (openvpn,
  /// wireguard, amneziawg; keys of AmneziaVPN: amnezia-openvpn, amnezia-awg,
  /// amnezia-api = subscription, amnezia = other), url (the server) and
  /// comment (what a key tells about itself) are read from it by the core.
  static const SecretKind SECRET_VPN =
      SecretKind._(7, _omitEnumNames ? '' : 'SECRET_VPN');

  static const $core.List<SecretKind> values = <SecretKind>[
    SECRET_KIND_UNSPECIFIED,
    SECRET_PASSWORD,
    SECRET_SSH,
    SECRET_WEB3,
    SECRET_TOTP,
    SECRET_SERVER,
    SECRET_GPG,
    SECRET_VPN,
  ];

  static final $core.List<SecretKind?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 7);
  static SecretKind? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const SecretKind._(super.value, super.name);
}

class Web3Network extends $pb.ProtobufEnum {
  static const Web3Network WEB3_NETWORK_UNSPECIFIED =
      Web3Network._(0, _omitEnumNames ? '' : 'WEB3_NETWORK_UNSPECIFIED');
  static const Web3Network WEB3_EVM =
      Web3Network._(1, _omitEnumNames ? '' : 'WEB3_EVM');
  static const Web3Network WEB3_SOLANA =
      Web3Network._(2, _omitEnumNames ? '' : 'WEB3_SOLANA');

  static const $core.List<Web3Network> values = <Web3Network>[
    WEB3_NETWORK_UNSPECIFIED,
    WEB3_EVM,
    WEB3_SOLANA,
  ];

  static final $core.List<Web3Network?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 2);
  static Web3Network? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const Web3Network._(super.value, super.name);
}

class KeyAlgorithm extends $pb.ProtobufEnum {
  static const KeyAlgorithm KEY_ALGORITHM_UNSPECIFIED =
      KeyAlgorithm._(0, _omitEnumNames ? '' : 'KEY_ALGORITHM_UNSPECIFIED');
  static const KeyAlgorithm KEY_ED25519 =
      KeyAlgorithm._(1, _omitEnumNames ? '' : 'KEY_ED25519');
  static const KeyAlgorithm KEY_RSA4096 =
      KeyAlgorithm._(2, _omitEnumNames ? '' : 'KEY_RSA4096');

  static const $core.List<KeyAlgorithm> values = <KeyAlgorithm>[
    KEY_ALGORITHM_UNSPECIFIED,
    KEY_ED25519,
    KEY_RSA4096,
  ];

  static final $core.List<KeyAlgorithm?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 2);
  static KeyAlgorithm? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const KeyAlgorithm._(super.value, super.name);
}

class ServerAuth extends $pb.ProtobufEnum {
  static const ServerAuth SERVER_AUTH_UNSPECIFIED =
      ServerAuth._(0, _omitEnumNames ? '' : 'SERVER_AUTH_UNSPECIFIED');
  static const ServerAuth SERVER_AUTH_PASSWORD =
      ServerAuth._(1, _omitEnumNames ? '' : 'SERVER_AUTH_PASSWORD');
  static const ServerAuth SERVER_AUTH_SSH_KEY =
      ServerAuth._(2, _omitEnumNames ? '' : 'SERVER_AUTH_SSH_KEY');
  static const ServerAuth SERVER_AUTH_AGENT =
      ServerAuth._(3, _omitEnumNames ? '' : 'SERVER_AUTH_AGENT');

  static const $core.List<ServerAuth> values = <ServerAuth>[
    SERVER_AUTH_UNSPECIFIED,
    SERVER_AUTH_PASSWORD,
    SERVER_AUTH_SSH_KEY,
    SERVER_AUTH_AGENT,
  ];

  static final $core.List<ServerAuth?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 3);
  static ServerAuth? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const ServerAuth._(super.value, super.name);
}

class ServerProtocol extends $pb.ProtobufEnum {
  static const ServerProtocol SERVER_PROTOCOL_SSH =
      ServerProtocol._(0, _omitEnumNames ? '' : 'SERVER_PROTOCOL_SSH');
  static const ServerProtocol SERVER_PROTOCOL_RDP =
      ServerProtocol._(1, _omitEnumNames ? '' : 'SERVER_PROTOCOL_RDP');

  static const $core.List<ServerProtocol> values = <ServerProtocol>[
    SERVER_PROTOCOL_SSH,
    SERVER_PROTOCOL_RDP,
  ];

  static final $core.List<ServerProtocol?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 1);
  static ServerProtocol? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const ServerProtocol._(super.value, super.name);
}

class SecretImportStatus extends $pb.ProtobufEnum {
  static const SecretImportStatus IMPORT_ADDED =
      SecretImportStatus._(0, _omitEnumNames ? '' : 'IMPORT_ADDED');
  static const SecretImportStatus IMPORT_DUPLICATE =
      SecretImportStatus._(1, _omitEnumNames ? '' : 'IMPORT_DUPLICATE');
  static const SecretImportStatus IMPORT_FAILED =
      SecretImportStatus._(2, _omitEnumNames ? '' : 'IMPORT_FAILED');

  static const $core.List<SecretImportStatus> values = <SecretImportStatus>[
    IMPORT_ADDED,
    IMPORT_DUPLICATE,
    IMPORT_FAILED,
  ];

  static final $core.List<SecretImportStatus?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 2);
  static SecretImportStatus? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const SecretImportStatus._(super.value, super.name);
}

class Transfer_Kind extends $pb.ProtobufEnum {
  static const Transfer_Kind KIND_UNSPECIFIED =
      Transfer_Kind._(0, _omitEnumNames ? '' : 'KIND_UNSPECIFIED');
  static const Transfer_Kind DOWNLOAD =
      Transfer_Kind._(1, _omitEnumNames ? '' : 'DOWNLOAD');
  static const Transfer_Kind UPLOAD =
      Transfer_Kind._(2, _omitEnumNames ? '' : 'UPLOAD');

  static const $core.List<Transfer_Kind> values = <Transfer_Kind>[
    KIND_UNSPECIFIED,
    DOWNLOAD,
    UPLOAD,
  ];

  static final $core.List<Transfer_Kind?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 2);
  static Transfer_Kind? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const Transfer_Kind._(super.value, super.name);
}

class Transfer_State extends $pb.ProtobufEnum {
  static const Transfer_State STATE_UNSPECIFIED =
      Transfer_State._(0, _omitEnumNames ? '' : 'STATE_UNSPECIFIED');
  static const Transfer_State RUNNING =
      Transfer_State._(1, _omitEnumNames ? '' : 'RUNNING');
  static const Transfer_State DONE =
      Transfer_State._(2, _omitEnumNames ? '' : 'DONE');
  static const Transfer_State FAILED =
      Transfer_State._(3, _omitEnumNames ? '' : 'FAILED');
  static const Transfer_State CANCELLED =
      Transfer_State._(4, _omitEnumNames ? '' : 'CANCELLED');

  static const $core.List<Transfer_State> values = <Transfer_State>[
    STATE_UNSPECIFIED,
    RUNNING,
    DONE,
    FAILED,
    CANCELLED,
  ];

  static final $core.List<Transfer_State?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 4);
  static Transfer_State? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const Transfer_State._(super.value, super.name);
}

class Event_Kind extends $pb.ProtobufEnum {
  static const Event_Kind KIND_UNSPECIFIED =
      Event_Kind._(0, _omitEnumNames ? '' : 'KIND_UNSPECIFIED');
  static const Event_Kind TREE_CHANGED =
      Event_Kind._(1, _omitEnumNames ? '' : 'TREE_CHANGED');
  static const Event_Kind STATE_CHANGED =
      Event_Kind._(2, _omitEnumNames ? '' : 'STATE_CHANGED');
  static const Event_Kind SYNC_DONE =
      Event_Kind._(3, _omitEnumNames ? '' : 'SYNC_DONE');
  static const Event_Kind SYNC_ERROR =
      Event_Kind._(4, _omitEnumNames ? '' : 'SYNC_ERROR');
  static const Event_Kind SECRETS_CHANGED =
      Event_Kind._(5, _omitEnumNames ? '' : 'SECRETS_CHANGED');
  static const Event_Kind APPS_CHANGED =
      Event_Kind._(6, _omitEnumNames ? '' : 'APPS_CHANGED');
  static const Event_Kind TRANSFERS_CHANGED =
      Event_Kind._(7, _omitEnumNames ? '' : 'TRANSFERS_CHANGED');

  static const $core.List<Event_Kind> values = <Event_Kind>[
    KIND_UNSPECIFIED,
    TREE_CHANGED,
    STATE_CHANGED,
    SYNC_DONE,
    SYNC_ERROR,
    SECRETS_CHANGED,
    APPS_CHANGED,
    TRANSFERS_CHANGED,
  ];

  static final $core.List<Event_Kind?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 7);
  static Event_Kind? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const Event_Kind._(super.value, super.name);
}

const $core.bool _omitEnumNames =
    $core.bool.fromEnvironment('protobuf.omit_enum_names');
