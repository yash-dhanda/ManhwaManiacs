
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/features/downloads/models/chapter_identity.dart';
import 'package:manhwamaniacs/features/downloads/queue/download_queue_controller.dart';
import 'package:manhwamaniacs/skins/cinematic/icons/icon_roles.g.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_icon_button.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_progress.dart';
import 'package:manhwamaniacs/skins/cinematic/tokens.g.dart';
import 'package:manhwamaniacs/skins/cinematic/type.dart';

/// `12.4 MB`, `830 KB`, `1.2 GB`: one decimal from MB up, whole KB below.
String formatBytes(num bytes) {
  const kb = 1024;
  const mb = 1024 * kb;
  const gb = 1024 * mb;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  return '${(bytes / kb).round()} KB';
}

/// `1.2 MB/s`, `340 KB/s`; `0 KB/s` while nothing has moved yet.
String formatSpeed(double bytesPerSec) => '${formatBytes(bytesPerSec < 0 ? 0 : bytesPerSec)}/s';

/// `42%`, clamped to 0..100.
String formatPercent(double fraction) => '${(fraction.clamp(0.0, 1.0) * 100).floor()}%';

/// Combined progress over every chapter whose page total is known; null when none is.
double? overallFraction(Iterable<ChapterLiveProgress> live) {
  var done = 0, total = 0;
  for (final p in live) {
    if (p.pageTotal <= 0) continue;
    done += p.pagesDone.clamp(0, p.pageTotal);
    total += p.pageTotal;
  }
  return total == 0 ? null : done / total;
}

/// The label a live row carries: the series (Downloads tab only) and the chapter.
typedef LiveRowLabel = ({String? series, String chapter});

/// One live line per chapter in flight, under a combined summary line. Rebuilds on the queue's live
/// list only (about once per page and once per speed sample), never on the rest of the state.
///
/// [series] limits it to one series (the series page); [labelOf] names a chapter, returning null to
/// fall back to the raw chapter key. Renders nothing when no chapter is in flight.
class LiveDownloads extends ConsumerWidget {
  const LiveDownloads({super.key, required this.labelOf, this.series, this.onRemove, this.showSeries = true});

  final SeriesIdentity? series;
  final LiveRowLabel? Function(ChapterIdentity id) labelOf;
  final void Function(ChapterIdentity id)? onRemove;
  final bool showSeries;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(downloadQueueControllerProvider.select((s) => s.live));
    final live = series == null
        ? all
        : [for (final p in all) if (p.identity.sourceId == series!.sourceId && p.identity.seriesKey == series!.seriesKey) p];
    if (live.isEmpty) return const SizedBox.shrink();
    final c = context.cine;
    final speed = live.fold<double>(0, (a, p) => a + p.bytesPerSec);
    final overall = overallFraction(live);
    return Column(
      key: const Key('live-downloads'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LiveSummaryLine(speed: speed, active: live.length, overall: overall),
        SizedBox(height: c.space2),
        for (final p in live)
          LiveChapterRow(
            key: ValueKey('live-${p.rowId}'),
            progress: p,
            label: labelOf(p.identity) ?? (series: null, chapter: 'CH ${p.identity.chapterKey}'),
            showSeries: showSeries,
            onRemove: onRemove == null ? null : () => onRemove!(p.identity),
          ),
      ],
    );
  }
}

TextStyle _mono(BuildContext context, CineTextRole role, Color color) =>
    CineText.style(context, role).copyWith(color: color, fontFeatures: const [FontFeature.tabularFigures()]);

/// `12.4 MB/S · 10 CHAPTERS · 43%`: mono, tabular, one line.
class LiveSummaryLine extends StatelessWidget {
  const LiveSummaryLine({super.key, required this.speed, required this.active, required this.overall});
  final double speed;
  final int active;
  final double? overall;

  @override
  Widget build(BuildContext context) {
    final c = context.cine;
    final text = [
      formatSpeed(speed),
      '$active ${active == 1 ? 'CHAPTER' : 'CHAPTERS'}',
      if (overall != null) formatPercent(overall!),
    ].join(' · ').toUpperCase();
    return Semantics(
      label: 'Downloading $active ${active == 1 ? 'chapter' : 'chapters'} at ${formatSpeed(speed)}'
          '${overall == null ? '' : ', ${formatPercent(overall!)} done'}',
      excludeSemantics: true,
      child: Text(
        text,
        key: const Key('live-summary'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: _mono(context, c.typeFolio, c.colorInk100),
        textScaler: CineText.scaler(context, c.typeFolio),
      ),
    );
  }
}

/// One chapter in flight: title line, rule + percentage, then pages / MB / speed.
class LiveChapterRow extends StatelessWidget {
  const LiveChapterRow({super.key, required this.progress, required this.label, this.showSeries = true, this.onRemove});
  final ChapterLiveProgress progress;
  final LiveRowLabel label;
  final bool showSeries;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final c = context.cine;
    final p = progress;
    final fraction = p.fraction;
    final est = p.estimatedTotalBytes;
    final title = showSeries && label.series != null ? '${label.series} · ${label.chapter}' : label.chapter;
    final style = _mono(context, c.typeFolio, c.colorInk60);
    final scaler = CineText.scaler(context, c.typeFolio);
    final pages = p.pageTotal > 0 ? '${p.pagesDone.clamp(0, p.pageTotal)} OF ${p.pageTotal}' : 'PAGES …';
    final size = est == null ? formatBytes(p.bytesDone) : '${formatBytes(p.bytesDone)} OF ~${formatBytes(est)}';
    return Container(
      key: ValueKey('live-row-${p.rowId}'),
      decoration: BoxDecoration(border: Border(bottom: c.ruleHair)),
      padding: EdgeInsets.only(bottom: c.space2),
      margin: EdgeInsets.only(bottom: c.space2),
      child: Semantics(
        label: '$title, ${fraction == null ? 'starting' : formatPercent(fraction)}, ${formatSpeed(p.bytesPerSec)}',
        excludeSemantics: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: CineRoleText(title, c.typeTitle, maxLines: 1, overflow: TextOverflow.ellipsis)),
                if (onRemove != null)
                  CineIconButton(
                    label: 'Remove ${label.chapter.toLowerCase()} from queue',
                    role: CineIconRole.close,
                    onPressed: onRemove,
                  ),
              ],
            ),
            SizedBox(height: c.space1),
            Row(
              children: [
                Expanded(child: fraction == null ? const CineIndeterminateRule() : CineRuleProgress(value: fraction)),
                SizedBox(width: c.space2),
                SizedBox(
                  width: 44,
                  child: Text(
                    fraction == null ? '…' : formatPercent(fraction),
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    style: _mono(context, c.typeFolio, c.colorInk100),
                    textScaler: scaler,
                  ),
                ),
              ],
            ),
            SizedBox(height: c.space1),
            Row(
              children: [
                Expanded(flex: 3, child: Text(pages, maxLines: 1, overflow: TextOverflow.ellipsis, style: style, textScaler: scaler)),
                Expanded(flex: 5, child: Text(size, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: style, textScaler: scaler)),
                Expanded(flex: 3, child: Text(formatSpeed(p.bytesPerSec).toUpperCase(), maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.right, style: style, textScaler: scaler)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
