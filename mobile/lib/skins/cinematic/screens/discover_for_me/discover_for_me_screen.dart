import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:manhwamaniacs/core/error/app_error.dart';
import 'package:manhwamaniacs/features/auth/providers/session_offline_provider.dart';
import 'package:manhwamaniacs/features/discover_for_me/deck/discover_labels.dart';
import 'package:manhwamaniacs/features/discover_for_me/deck/swipe_deck.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/swipe_action.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/deck_controller.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/interview_controller.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/swipe_outbox.dart';
import 'package:manhwamaniacs/features/library/models/world_item.dart';
import 'package:manhwamaniacs/features/library/providers/device_online_provider.dart';
import 'package:manhwamaniacs/features/updates/providers/updates_provider.dart';
import 'package:manhwamaniacs/skins/cinematic/feedback.dart';
import 'package:manhwamaniacs/skins/cinematic/icons/icon_roles.g.dart';
import 'package:manhwamaniacs/skins/cinematic/motion.dart';
import 'package:manhwamaniacs/skins/cinematic/parts/quick_look_builders.dart' show openSeries;
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_announce.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_banner_strip.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_button.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_confirm_dialog.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_icon_button.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_menu.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_notice.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_progress.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/glyphs.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/toasts.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/discover_for_me/deck_card.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/discover_for_me/interview_view.dart';
import 'package:manhwamaniacs/skins/cinematic/shell/cine_scaffold.dart';
import 'package:manhwamaniacs/skins/cinematic/tokens.g.dart';
import 'package:manhwamaniacs/skins/cinematic/type.dart';
import 'package:manhwamaniacs/skins/contract.g.dart';

/// `/discover/for-me` (cinematic 9.1.3): an endless deck of recommendations the reader throws left
/// (pass), right (start reading) or up (already read), with the interview that tunes it one `Refine`
/// away. The deck is the magazine's proof sheet: each title a plate, and the verdict a rubber stamp.
class DiscoverForMeScreen extends ConsumerStatefulWidget {
  const DiscoverForMeScreen({super.key});

  @override
  ConsumerState<DiscoverForMeScreen> createState() => _DiscoverForMeScreenState();
}

class _DiscoverForMeScreenState extends ConsumerState<DiscoverForMeScreen> {
  final SwipeDeckController _deck = SwipeDeckController();
  final GlobalKey _menuKey = GlobalKey();

  /// The verdict came from a button, which has already given its own feedback.
  bool _viaButton = false;

  @override
  void initState() {
    super.initState();
    // Swipes parked from an earlier visit go out as soon as the screen is here again.
    Future.microtask(() => mounted ? ref.read(swipeOutboxProvider.notifier).flush() : null);
  }

  CineToastsNotifier get _toasts => ref.read(cineToastsProvider.notifier);

  void _onSwiped(DeckEntry entry, SwipeDirection direction) {
    final action = actionFor(direction);
    final item = ref.read(deckControllerProvider.notifier).swipe(action);
    final byButton = _viaButton;
    _viaButton = false;
    if (item == null) return;
    if (!byButton) cineFeedback(context, direction == SwipeDirection.right ? HapticEvent.tapPrimary : HapticEvent.tapSecondary);
    cineAnnounce(context, verdictLine(item, action));
    if (action == SwipeAction.startReading) unawaited(_startReading(item));
  }

  /// Right swipe: a title on one of the reader's sources is followed and its series page opens,
  /// one tap from reading (Back returns to the next card); any other is kept, with a way to look for it.
  Future<void> _startReading(WorldItem item) async {
    final source = item.openTarget;
    if (source == null) {
      _toasts.action(kNotOnSourcesToast, label: 'Search', onAction: () => context.go(Routes.discover({'q': item.title})));
      return;
    }
    final followed = ref.read(updatesProvider.notifier).followSeries(sourceId: source.sourceId, seriesKey: source.seriesKey);
    openSeries(context, source.sourceId, source.seriesKey);
    final err = await followed;
    if (!mounted) return;
    if (err == null) {
      cineFeedback(context, HapticEvent.followAdd, sound: SoundEvent.followAdd);
    } else {
      _toasts.error(err is ApiError && err.code == 'follow_limit_reached' ? "You're following 1,000 series, the limit for a profile." : "Couldn't follow ${item.title}.");
    }
  }

  void _throw(SwipeDirection direction) {
    _viaButton = true;
    unawaited(_deck.swipe(direction));
  }

  void _undo() {
    final last = ref.read(deckControllerProvider).last;
    final item = ref.read(deckControllerProvider.notifier).undo();
    if (item == null) return;
    cineFeedback(context, HapticEvent.undo, sound: SoundEvent.undo);
    cineAnnounce(context, 'Undone. ${item.title} is back on top.');
    // A right swipe on a title of the reader's sources also followed it. Undo takes back the verdict,
    // not the library entry (the series page's own Following button does that), and says so.
    if (last?.action == SwipeAction.startReading && item.openTarget != null) _toasts.info('Undone. ${item.title} stays in your library.');
  }

  Future<void> _menu() async {
    final box = _menuKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached) return;
    await showCineMenu<void>(context, anchor: box.localToGlobal(Offset.zero) & box.size, entries: [
      CineMenuEntry<void>(label: 'How this works', glyph: CineGlyph.sparkle, onSelected: () => unawaited(_how())),
      CineMenuEntry<void>(label: 'Refine your answers', glyph: CineGlyph.check, onSelected: ref.read(interviewControllerProvider.notifier).open),
    ],);
  }

  Future<void> _how() => showCineConfirm(
        context,
        title: 'How this works',
        body: 'Swipe a card left to pass, right to start reading, or up if you have already read it elsewhere; the three buttons do the same. '
            'Every swipe teaches the deck what to deal next. A title on one of your sources is added to your library and opened; any other is saved for later. '
            'Undo takes back your last swipe. Refine changes your answers whenever you like.',
        confirmLabel: 'Got it',
        cancelLabel: 'Close',
      );

  @override
  Widget build(BuildContext context) {
    final c = context.cine;
    final tablet = MediaQuery.sizeOf(context).width >= 600;
    final pad = tablet ? c.space8 : c.space4;
    final deck = ref.watch(deckControllerProvider);
    final iv = ref.watch(interviewControllerProvider);
    final offline = ref.watch(sessionOfflineProvider) || !(ref.watch(deviceOnlineProvider).valueOrNull ?? true);
    ref.listen<int>(swipeOutboxProvider.select((s) => s.failureSerial), (prev, next) {
      if (next > (prev ?? 0)) _toasts.info("Some swipes haven't saved yet. We'll keep trying.");
    });

    final Widget body;
    if (iv.open) {
      body = _Scrolling(pad: pad, child: CineInterviewFlow(view: iv));
    } else if (iv.loading && iv.data == null) {
      body = const Center(child: CineLeaderDial());
    } else if (iv.showIntro) {
      body = _Scrolling(pad: pad, child: CineInterviewIntro(total: iv.data?.total ?? 0));
    } else {
      body = _deckBody(context, deck, iv, offline: offline, pad: pad);
    }

    return CineScaffold(
      firstRunNote: false,
      body: Scaffold(
        backgroundColor: c.colorPaper0,
        body: SafeArea(
          child: CineBelowHead(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: EdgeInsets.fromLTRB(pad, c.space2, pad, c.space2),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      CineRoleText('No. 12 — FOR ME', c.typeKicker, color: c.colorInk45),
                      Semantics(header: true, child: CineRoleText('Discover for me', c.typeSubhead)),
                    ],),
                  ),
                  if (!iv.open) CineButton(label: 'Refine', variant: CineButtonVariant.quiet, size: CineButtonSize.sm, onPressed: ref.read(interviewControllerProvider.notifier).open),
                  KeyedSubtree(key: _menuKey, child: CineIconButton(label: 'More options', role: CineIconRole.overflow, onPressed: () => unawaited(_menu()))),
                ],),
              ),
              Divider(height: 1, thickness: 1, color: c.colorRule1),
              Expanded(child: body),
            ],),
          ),
        ),
      ),
    );
  }

  Widget _deckBody(BuildContext context, DeckState deck, InterviewView iv, {required bool offline, required double pad}) {
    final c = context.cine;
    final reduced = CineMotion.reduced(context);
    final retry = ref.read(deckControllerProvider.notifier).retry;
    final network = deck.failure is NetworkError || deck.failure is TimeoutError;

    if (deck.queue.isEmpty) {
      if (deck.loading && deck.failure == null) return const Center(child: CineLeaderDial());
      return _Scrolling(
        pad: pad,
        child: switch (deck) {
          _ when deck.failure != null && (offline || network) => CineNotice(
              tone: CineNoticeTone.offline,
              headline: "You're offline.",
              deck: 'The deck needs a connection to deal. Swipes you have made are kept and go out when you are back.',
              primary: CineNoticeAction('Try again', () => unawaited(retry())),
            ),
          _ when deck.failure != null => CineNotice(
              tone: CineNoticeTone.error,
              headline: "The deck couldn't be dealt.",
              deck: 'The server did not give us the next titles. Your swipes so far are safe.',
              primary: CineNoticeAction('Try again', () => unawaited(retry())),
            ),
          _ => CineNotice(
              tone: CineNoticeTone.empty,
              kicker: 'END OF THE STACK',
              headline: deck.exhausted ? "That's every title we can find." : 'Nothing new to show right now.',
              deck: deck.unavailableReason != null
                  ? 'The catalogue is out of reach: ${deck.unavailableReason}'
                  : 'Refine your answers to widen the picks, or check back later.',
              primary: CineNoticeAction('Refine', ref.read(interviewControllerProvider.notifier).open),
              quiet: CineNoticeAction('Try again', () => unawaited(retry())),
            ),
        },
      );
    }

    final top = deck.top;
    final swipeable = top is CardEntry;
    final width = MediaQuery.sizeOf(context).width;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (offline)
        const CineBannerStrip(tone: CineBannerTone.plain, kicker: 'OFFLINE EDITION', line: 'Swipes are kept and sync when you are back.')
      else if (deck.failure != null)
        CineBannerStrip(line: "Couldn't load more titles.", actions: [CineBannerAction('Try again', () => unawaited(retry()))])
      else if (deck.unavailableReason != null)
        CineBannerStrip(line: 'The catalogue is out of reach: ${deck.unavailableReason}'),
      Expanded(
        child: Padding(
          padding: EdgeInsets.fromLTRB(pad, c.space4, pad, c.space3),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: width >= 600 ? 440 : double.infinity),
              child: SwipeDeck<DeckEntry>(
                items: deck.queue,
                itemKey: (e) => e.key,
                controller: _deck,
                reduceMotion: reduced,
                isSwipeable: (e) => e is CardEntry,
                actionLabels: kVerdictLabels,
                onArmed: (d) {
                  if (d != null) cineFeedback(context, HapticEvent.select);
                },
                onSwiped: _onSwiped,
                stampBuilder: (context, d) => CineDeckStamp(direction: d),
                cardBuilder: (context, e, isTop) => switch (e) {
                  CardEntry() => CineDeckCard(item: e.item, top: isTop),
                  QuestionEntry() => CineQuestionCard(
                      question: e.question,
                      top: isTop,
                      onAnswer: (v) => ref.read(deckControllerProvider.notifier).answerQuestion(e.question, v),
                      onSkip: () => ref.read(deckControllerProvider.notifier).skipQuestion(e.question),
                    ),
                },
              ),
            ),
          ),
        ),
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(pad, 0, pad, c.space2),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          CineButton(label: 'Undo', variant: CineButtonVariant.quiet, size: CineButtonSize.sm, icon: CineIconRole.refresh, onPressed: deck.canUndo ? _undo : null),
          SizedBox(width: c.space3),
          CineIconButton(label: kVerdictLabels[SwipeDirection.left]!, codepoint: CineGlyph.x, variant: CineIconButtonVariant.ruled, onPressed: swipeable ? () => _throw(SwipeDirection.left) : null),
          SizedBox(width: c.space3),
          CineIconButton(label: kVerdictLabels[SwipeDirection.up]!, codepoint: CineGlyph.check, variant: CineIconButtonVariant.ruled, onPressed: swipeable ? () => _throw(SwipeDirection.up) : null),
          SizedBox(width: c.space3),
          CineButton(label: kVerdictLabels[SwipeDirection.right]!, variant: CineButtonVariant.play, onPressed: swipeable ? () => _throw(SwipeDirection.right) : null),
        ],),
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(pad, 0, pad, c.space3),
        child: CineRoleText(
          'Left to pass · up if read · right to start'
          '${iv.data == null ? '' : ' · ${iv.progressLabel} answered'}',
          c.typeCaption,
          color: c.colorInk45,
          textAlign: TextAlign.center,
        ),
      ),
    ],);
  }
}

/// A body that scrolls when it has to (the interview on a small screen, a notice).
class _Scrolling extends StatelessWidget {
  const _Scrolling({required this.pad, required this.child});
  final double pad;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.cine;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(pad, c.space6, pad, c.space10),
      child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560), child: child)),
    );
  }
}
