import 'dart:async';

import 'package:flutter/material.dart';

import 'app.dart';
import 'core/desktop/desktop_entry.dart';
import 'core/desktop/desktop_window.dart';
import 'core/settings/app_settings.dart';
import 'data/biometric.dart';
import 'data/local_copies.dart';
import 'data/rpc/endpoint.dart';
import 'presentation/core/core_cubit.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppSettings.load();
  await Biometric.refresh();
  await DesktopWindow.instance.init();
  unawaited(registerDesktopEntry());
  unawaited(LocalCopies.clean());
  final core = CoreCubit(CoreLauncher.forPlatform())..connect();
  DesktopWindow.instance.stopService = core.stopService;
  runApp(ShardApp(core: core));
}
