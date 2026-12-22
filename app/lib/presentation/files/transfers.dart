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

/// The header pill of the transfer queue: what runs and how far it got, or
/// how the last transfers ended. Hidden while the queue is empty; a tap
/// opens the list.
class TransfersPill extends StatelessWidget {
  const TransfersPill({super.key, this.after});

  /// Shown right of the pill, and hidden with it (the header's separator).
  final Widget? after;

  @override
  Widget build(BuildContext context) {
    final core = context.watch<CoreCubit>().state;
    final s = _Summary.of(core);
    if (s == null) return const SizedBox.shrink();
    final pill = _pill(context, s);
    final after = this.after;
    return after == null ? pill : Row(mainAxisSize: MainAxisSize.min, children: [pill, after]);
  }

  Widget _pill(BuildContext context, _Summary s) {
    final (icon, tone, text) = switch (s) {
      _Summary(running: > 0) => (Icons.swap_vert, HmTone.accent, s.total > 0 ? '${s.running} · ${(s.done * 100 ~/ s.total).clamp(0, 100)}%' : '${s.running}'),
      _Summary(failed: > 0) => (Icons.error_outline, HmTone.error, tr('${s.failed} failed', 'ошибок: ${s.failed}')),
      _ => (Icons.check, HmTone.ok, tr('done', 'готово')),
    };
    return Semantics(
      button: true,
      label: tr('Transfers', 'Передачи'),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => showTransfers(context),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: Hm.of(context).mobile ? 44 : 0),
            child: Center(
              widthFactor: 1,
              child: HmPill(
                tone: tone,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (s.running > 0) const SizedBox.square(dimension: 10, child: HmSpinner(color: HmColors.accent)) else Icon(icon, size: 12),
                    const SizedBox(width: 6),
                    Text(text.toUpperCase()),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What the pill shows: running transfers (with pinning) and their bytes.
class _Summary {
  const _Summary(this.running, this.failed, this.done, this.total);

  final int running;
  final int failed;
  final int done;
  final int total;

  static _Summary? of(CoreState core) {
    final st = core.status;
    final pinning = st != null && st.pinning;
    if (core.transfers.isEmpty && !pinning) return null;
    var running = 0, failed = 0, done = 0, total = 0;
    for (final t in core.transfers) {
      switch (t.state) {
        case pb.Transfer_State.RUNNING:
          running++;
          done += t.doneBytes.toInt();
          total += t.totalBytes.toInt();
        case pb.Transfer_State.FAILED:
          failed++;
        default:
      }
    }
    if (pinning) {
      running++;
      total += st.pinnedBytes.toInt();
      done += (st.pinnedBytes - st.pinnedMissingBytes).toInt();
    }
    return _Summary(running, failed, done, total);
  }
}

/// Opens the transfer queue; it updates while open.
Future<void> showTransfers(BuildContext context) {
  final core = context.read<CoreCubit>();
  Widget scoped(Widget child) => BlocProvider<CoreCubit>.value(value: core, child: child);
  return showHmModal<void>(
    context,
    title: tr('Transfers', 'Передачи'),
    body: (_) => scoped(const _TransferList()),
    actions: (ctx) => [
      HmButton(tr('Close', 'Закрыть'), variant: HmVariant.neutral, expand: Hm.of(ctx).mobile, onPressed: () => Navigator.pop(ctx)),
      scoped(
        BlocBuilder<CoreCubit, CoreState>(
          builder: (ctx, st) => HmButton(
            tr('Clear finished', 'Очистить завершённые'),
            icon: Icons.clear_all,
            expand: Hm.of(ctx).mobile,
            onPressed: st.transfers.any((t) => t.state != pb.Transfer_State.RUNNING)
                ? () async {
                    try {
                      await core.clearTransfers();
                    } catch (e) {
                      Toasts.error(tr('Error', 'Ошибка'), errorText(e));
                    }
                  }
                : null,
          ),
        ),
      ),
    ],
  );
}

class _TransferList extends StatelessWidget {
  const _TransferList();

  @override
  Widget build(BuildContext context) {
    final core = context.watch<CoreCubit>().state;
    final st = core.status;
    final pinning = st != null && st.pinning;
    if (core.transfers.isEmpty && !pinning) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Text(tr('No uploads or downloads yet.', 'Загрузок и скачиваний пока нет.'), style: HmText.small, textAlign: TextAlign.center),
      );
    }
    final rows = <Widget>[if (pinning) _PinningRow(status: st), for (final t in core.transfers) _TransferRow(t: t, key: ValueKey(t.id))];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, r) in rows.indexed) ...[if (i > 0) Container(height: 1, color: HmColors.border), r],
      ],
    );
  }
}

class _TransferRow extends StatelessWidget {
  const _TransferRow({super.key, required this.t});

  final pb.Transfer t;

  @override
  Widget build(BuildContext context) {
    final up = t.kind == pb.Transfer_Kind.UPLOAD;
    final total = t.totalBytes.toInt();
    final done = t.doneBytes.toInt();
    final name = up && t.files > 1 ? tr('${t.name} and ${t.files - 1} more', '${t.name} и ещё ${t.files - 1}') : t.name;
    final (badge, tone) = switch (t.state) {
      pb.Transfer_State.RUNNING => (up ? tr('uploading', 'загрузка') : tr('downloading', 'скачивание'), HmTone.accent),
      pb.Transfer_State.DONE => (up ? tr('uploaded', 'загружено') : tr('downloaded', 'скачано'), HmTone.ok),
      pb.Transfer_State.FAILED => (tr('failed', 'ошибка'), HmTone.error),
      _ => (tr('cancelled', 'отменено'), HmTone.neutral),
    };
    final running = t.state == pb.Transfer_State.RUNNING;
    final String detail;
    if (running) {
      detail = up && total > 0 && done >= total
          ? tr('${formatSize(total)}, finishing…', '${formatSize(total)}, завершение…')
          : total > 0
          ? tr('${formatSize(done)} of ${formatSize(total)} · ${done * 100 ~/ total}%', '${formatSize(done)} из ${formatSize(total)} · ${done * 100 ~/ total}%')
          : formatSize(done);
    } else {
      detail = '${formatSize(total)} · ${formatTime(t.endedUnix)}';
    }
    return _Row(
      icon: up ? Icons.upload_outlined : Icons.download_outlined,
      name: name,
      path: up ? tr('to ${t.path}', 'в ${t.path}') : t.path,
      badge: HmBadge(badge, tone: tone),
      detail: detail,
      error: t.state == pb.Transfer_State.FAILED ? t.error : null,
      progress: running && total > 0 ? done / total : null,
      action: running
          ? HmActionButton(
              icon: Icons.close,
              label: tr('Cancel', 'Отменить'),
              kind: HmAction.delete,
              onPressed: () => context.read<CoreCubit>().cancelTransfer(t.id),
            )
          : null,
    );
  }
}

/// Pinned files downloading in the background.
class _PinningRow extends StatelessWidget {
  const _PinningRow({required this.status});

  final pb.StatusReply status;

  @override
  Widget build(BuildContext context) {
    final total = status.pinnedBytes.toInt();
    final have = total - status.pinnedMissingBytes.toInt();
    return _Row(
      icon: Icons.push_pin_outlined,
      name: tr('Files kept on this device', 'Файлы, хранимые на устройстве'),
      path: tr('in the background', 'в фоне'),
      badge: HmBadge(tr('downloading', 'скачивание'), tone: HmTone.accent),
      detail: total > 0 ? tr('${formatSize(have)} of ${formatSize(total)}', '${formatSize(have)} из ${formatSize(total)}') : tr('checking…', 'проверка…'),
      progress: total > 0 ? have / total : null,
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.icon, required this.name, required this.path, required this.badge, required this.detail, this.error, this.progress, this.action});

  final IconData icon;
  final String name;
  final String path;
  final Widget badge;
  final String detail;
  final String? error;
  final double? progress;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 16, color: HmColors.muted),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(name, style: HmText.bodyStrong, overflow: TextOverflow.ellipsis, maxLines: 1),
                  ),
                  const SizedBox(width: 8),
                  badge,
                ],
              ),
              const SizedBox(height: 2),
              Text(path, style: HmText.small, overflow: TextOverflow.ellipsis, maxLines: 1),
              if (progress != null) ...[const SizedBox(height: 6), HmProgress(value: progress!)],
              const SizedBox(height: 4),
              Text(detail, style: HmText.small),
              if (error != null && error!.isNotEmpty) ...[const SizedBox(height: 4), Text(error!, style: HmText.small.copyWith(color: HmColors.error))],
            ],
          ),
        ),
        if (action != null) ...[const SizedBox(width: 8), action!],
      ],
    ),
  );
}
