import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:manhwamaniacs/core/error/not_available.dart';
import 'package:manhwamaniacs/core/time/locked_until.dart';
import 'package:manhwamaniacs/features/reader/engine/chapter_locked_flow.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_frames.dart';
import 'package:manhwamaniacs/features/sources/providers/sources_provider.dart';
import 'package:manhwamaniacs/skins/back_parent.dart';
import 'package:manhwamaniacs/skins/cinematic/hit.dart';
import 'package:manhwamaniacs/skins/cinematic/icons/icon_roles.g.dart';
import 'package:manhwamaniacs/skins/cinematic/motion.dart' show CineFlicker, CineRuleDraw, CineRuleKind;
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_button.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_icon_button.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_not_available_notice.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_notice.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_progress.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/layout/cine_measure.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/reader/reader_series.dart';
import 'package:manhwamaniacs/skins/cinematic/tokens.g.dart';
import 'package:manhwamaniacs/skins/cinematic/type.dart';

/// The paper ground of the loading and failure states. They stand in for the reader, so a cold
/// open (nothing beneath) still backs to the series on Android; [onBack] adds the top-left Back the
/// loading state carries.
Widget _ground(BuildContext context, Widget child, {VoidCallback? onBack}) => SkinBackFallback(
      glass: false,
      child: ColoredBox(
        color: context.cine.colorPaper0,
        child: Material(
          color: const Color(0x00000000),
          child: onBack == null
              ? child
              : Stack(children: [
                  child,
                  Positioned(
                    top: MediaQuery.viewPaddingOf(context).top,
                    left: 8 + MediaQuery.viewPaddingOf(context).left,
                    child: CineIconButton(label: 'Back to the series', role: CineIconRole.back, onPressed: onBack),
                  ),
                ],),
        ),
      ),
    );

/// The chapter loading: three galley page plates at the manifest's (or 2:3) aspect in the strip
/// column (Flicker), the running head visible with `LOADING CH 142` and a 24 px leader dial after
/// 400 ms (cinematic 8.14.11).
class ReaderLoading extends ConsumerWidget {
  const ReaderLoading({super.key, this.chapterKey});

  final String? chapterKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.cine;
    final top = MediaQuery.viewPaddingOf(context).top;
    final width = MediaQuery.sizeOf(context).width;
    final column = width >= 600 ? 720.0 : width;
    return _ground(
      context,
      Stack(
        children: [
          Center(
            child: SizedBox(
              width: column,
              child: ListView(
                physics: const NeverScrollableScrollPhysics(),
                children: [
                  for (var i = 0; i < 3; i++)
                    AspectRatio(
                      aspectRatio: 2 / 3,
                      child: CineFlicker(index: i, child: ColoredBox(color: c.colorGalley)),
                    ),
                ],
              ),
            ),
          ),
          Positioned(
            top: top,
            left: 8,
            right: 8,
            child: Row(
              children: [
                CineIconButton(label: 'Back to the series', role: CineIconRole.back, onPressed: () => _back(context)),
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: BoxConstraints(minHeight: cineHitMin(context)),
                  child: Center(child: CineRoleText('LOADING ${chapterFolio(_number(context, ref))}', c.typeFolio, color: c.colorSpot)),
                ),
              ],
            ),
          ),
          const Center(child: CineLeaderDial(size: 24)),
        ],
      ),
    );
  }

  double? _number(BuildContext context, WidgetRef ref) {
    try {
      final params = GoRouterState.of(context).pathParameters;
      final source = params['sourceId'], series = params['seriesKey'] ?? params['seriesId'], chapter = params['chapterKey'] ?? params['chapterId'] ?? chapterKey;
      if (source == null || series == null || chapter == null) return null;
      return ref.watch(readerSeriesProvider((sourceId: source, seriesKey: series)))?.chapterOf(chapter)?.number;
    } catch (_) {
      return null;
    }
  }

  void _back(BuildContext context) => skinBack(context, glass: false);
}

/// What a chapter that did not open shows: the `NOT IN THIS ISSUE` notice for a removed or gated
/// series (worded identically for both), "This chapter has no pages." with `Back to the series`,
/// or a `CORRECTION` with the API message, `Try again` and `Go to the series`.
class ReaderFailureView extends StatelessWidget {
  const ReaderFailureView({super.key, required this.failure});

  final ReaderFailure failure;

  @override
  Widget build(BuildContext context) {
    final c = context.cine;
    final lock = chapterLockOf(failure.error);
    if (lock != null) {
      return _ground(
        context,
        onBack: failure.back,
        SafeArea(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: c.space4),
            child: SingleChildScrollView(child: CineChapterLocked(lock: lock, retry: failure.retry, back: failure.back)),
          ),
        ),
      );
    }
    final kind = failure.error == null ? null : notAvailableKind(failure.error!);
    final Widget notice;
    if (kind != null) {
      notice = CineNotAvailableNotice(kind: kind);
    } else if (failure.noPages) {
      notice = CineNotice(
        tone: CineNoticeTone.empty,
        headline: 'This chapter has no pages.',
        wholeScreen: true,
        primary: CineNoticeAction('Back to the series', failure.back),
      );
    } else {
      notice = CineNotice(
        tone: CineNoticeTone.error,
        headline: failure.error?.userMessage ?? "This chapter didn't load.",
        wholeScreen: true,
        primary: CineNoticeAction('Try again', failure.retry),
        quiet: CineNoticeAction('Go to the series', failure.back),
      );
    }
    return _ground(
      context,
      onBack: failure.back,
      SafeArea(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: c.space4),
          child: SingleChildScrollView(child: notice),
        ),
      ),
    );
  }
}

/// The read-all list failure (cinematic 8.14.11): the series' chapter list did not come through, so
/// there is nothing to read through.
class ReadAllListFailureView extends StatelessWidget {
  const ReadAllListFailureView({super.key, required this.onRetry, required this.onBack});

  /// The copy, exactly. The typed headline holds 60 graphemes, so the sentence is the deck.
  static const String deck = "This series' chapter list didn't come through, so there's nothing to read through.";
  final VoidCallback onRetry, onBack;

  @override
  Widget build(BuildContext context) {
    final c = context.cine;
    return _ground(
      context,
      onBack: onBack,
      SafeArea(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: c.space4),
          child: SingleChildScrollView(
            child: CineNotice(
              tone: CineNoticeTone.error,
              headline: "The list didn't load.",
              deck: deck,
              wholeScreen: true,
              primary: CineNoticeAction('Try again', onRetry),
              quiet: CineNoticeAction('Go to the series', onBack),
            ),
          ),
        ),
      ),
    );
  }
}

/// A chapter that is early access on its source (the reader's `423`): `EARLY ACCESS`, the ticking
/// `Opens in 3:27:14`, when that is on this device's clock, and `Go to the series`. No `Try again` while the
/// count runs; at zero the chapter is asked for once more after a short grace, and if it is still shut the
/// server's own words and `Try again` take over. With no instant the source gave none, so the server's message
/// stands with both actions.
class CineChapterLocked extends ConsumerWidget {
  const CineChapterLocked({super.key, required this.lock, required this.retry, required this.back});

  final ChapterLock lock;
  final VoidCallback retry, back;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = lock.sourceId;
    final sources = ref.watch(sourcesListProvider).valueOrNull ?? const [];
    final name = id == null ? null : sources.where((s) => s.id == id).map((s) => s.name).firstOrNull;
    return ChapterLockedFlow(
      lockedUntil: lock.lockedUntil,
      retry: retry,
      builder: (context, phase, left) => switch (phase) {
        ChapterLockPhase.counting => _LockedBody(
            headline: 'Opens in ${formatCountdown(left)}',
            semanticsHeadline: 'Opens in ${spokenRemaining(left)}',
            deck: '${name ?? 'The source'} opens this chapter to everyone at ${localOpenTime(lock.lockedUntil!)}.',
            quiet: CineNoticeAction('Go to the series', back),
          ),
        ChapterLockPhase.opening => _LockedBody(
            headline: 'Opening now',
            deck: 'Asking for the chapter.',
            quiet: CineNoticeAction('Go to the series', back),
          ),
        ChapterLockPhase.expired => _LockedBody(
            headline: lock.message,
            primary: CineNoticeAction('Try again', retry),
            quiet: CineNoticeAction('Go to the series', back),
          ),
      },
    );
  }
}

class _LockedBody extends StatelessWidget {
  const _LockedBody({required this.headline, this.semanticsHeadline, this.deck, this.primary, this.quiet});
  final String headline;
  final String? semanticsHeadline, deck;
  final CineNoticeAction? primary, quiet;

  @override
  Widget build(BuildContext context) {
    final c = context.cine;
    final top = MediaQuery.sizeOf(context).height * 0.15;
    return Padding(
      padding: EdgeInsets.only(top: top),
      child: Semantics(
        container: true,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(height: c.ruleHeavy.width, child: const CineRuleDraw(kind: CineRuleKind.heavy)),
          SizedBox(height: c.space4),
          CineRoleText('EARLY ACCESS', c.typeKicker, color: c.colorSpot),
          SizedBox(height: c.space2),
          // Set whole, not typed: a headline that changes every second must not retype itself.
          Semantics(header: true, headingLevel: 1, label: semanticsHeadline, excludeSemantics: semanticsHeadline != null, child: CineRoleText(headline, c.typeSubhead)),
          if (deck != null) ...[
            SizedBox(height: c.space3),
            CineMeasure(ch: 48, style: CineText.style(context, c.typeDeck), child: CineRoleText(deck!, c.typeDeck, color: c.colorInk60)),
          ],
          if (primary != null || quiet != null) ...[
            SizedBox(height: c.space6),
            Wrap(spacing: c.space4, runSpacing: c.space2, crossAxisAlignment: WrapCrossAlignment.center, children: [
              if (primary != null) CineButton(label: primary!.label, onPressed: primary!.onPressed),
              if (quiet != null) CineButton(label: quiet!.label, variant: CineButtonVariant.quiet, onPressed: quiet!.onPressed),
            ],),
          ],
        ],),
      ),
    );
  }
}
