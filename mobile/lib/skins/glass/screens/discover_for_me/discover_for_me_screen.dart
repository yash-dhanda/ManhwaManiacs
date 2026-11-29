import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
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
import 'package:manhwamaniacs/skins/contract.g.dart';
import 'package:manhwamaniacs/skins/glass/frame.dart';
import 'package:manhwamaniacs/skins/glass/primitives/alert.dart';
import 'package:manhwamaniacs/skins/glass/primitives/common.dart';
import 'package:manhwamaniacs/skins/glass/primitives/glass_button.dart';
import 'package:manhwamaniacs/skins/glass/primitives/glyphs.dart';
import 'package:manhwamaniacs/skins/glass/primitives/glyphs_more.dart';
import 'package:manhwamaniacs/skins/glass/primitives/icon_button.dart';
import 'package:manhwamaniacs/skins/glass/primitives/inline_notice.dart';
import 'package:manhwamaniacs/skins/glass/primitives/menu.dart';
import 'package:manhwamaniacs/skins/glass/primitives/skeleton.dart';
import 'package:manhwamaniacs/skins/glass/primitives/toast.dart';
import 'package:manhwamaniacs/skins/glass/screens/discover_for_me/deck_card.dart';
import 'package:manhwamaniacs/skins/glass/screens/discover_for_me/interview_view.dart';
import 'package:manhwamaniacs/skins/glass/screens/home/home_actions.dart' show openSeries;
import 'package:manhwamaniacs/skins/glass/shell/glass_scaffold.dart';
import 'package:manhwamaniacs/skins/glass/shell/shell_providers.dart' show glassOfflineProvider;
import 'package:manhwamaniacs/skins/glass/type.dart';
import 'package:manhwamaniacs/skins/skins.dart';

/// `/discover/for-me` (glass 9.1.2): an endless deck of recommendations the reader throws left
/// (pass), right (start reading) or up (already read), with the interview that tunes it one `Refine`
/// away. The card follows the finger and tilts, a stamp names the verdict as it nears its threshold,
/// and the card behind grows to take its place.
class GlassDiscoverForMeScreen extends ConsumerStatefulWidget {
  const GlassDiscoverForMeScreen({super.key});

  @override
  ConsumerState<GlassDiscoverForMeScreen> createState() => _GlassDiscoverForMeScreenState();
}

class _GlassDiscoverForMeScreenState extends ConsumerState<GlassDiscoverForMeScreen> {
  final SwipeDeckController _deck = SwipeDeckController();

  /// The verdict came from a button, which has already given its own feedback.
  bool _viaButton = false;

  @override
  void initState() {
    super.initState();
    // Swipes parked from an earlier visit go out as soon as the screen is here again.
    Future.microtask(() => mounted ? ref.read(swipeOutboxProvider.notifier).flush() : null);
  }

  void _toast(GlassToastSpec spec) => showGlassToast(ref, spec);

  void _announce(String message) {
    try {
      unawaited(SemanticsService.sendAnnouncement(View.of(context), message, Directionality.of(context)));
    } catch (_) {}
  }

  void _onSwiped(DeckEntry entry, SwipeDirection direction) {
    final action = actionFor(direction);
    final item = ref.read(deckControllerProvider.notifier).swipe(action);
    final byButton = _viaButton;
    _viaButton = false;
    if (item == null) return;
    if (!byButton) glassFire(ref, direction == SwipeDirection.right ? HapticEvent.tapPrimary : HapticEvent.tapSecondary);
    _announce(verdictLine(item, action));
    if (action == SwipeAction.startReading) unawaited(_startReading(item));
  }

  /// Right swipe: a title on one of the reader's sources is followed and its series page opens,
  /// one tap from reading (Back returns to the next card); any other is kept, with a way to look for it.
  Future<void> _startReading(WorldItem item) async {
    final source = item.openTarget;
    if (source == null) {
      _toast(GlassToastSpec(
        kNotOnSourcesToast,
        actionLabel: 'Search',
        onAction: () => unawaited(ref.read(skinRouterProvider).push<void>(Routes.discover({'q': item.title}))),
      ),);
      return;
    }
    final followed = ref.read(updatesProvider.notifier).followSeries(sourceId: source.sourceId, seriesKey: source.seriesKey);
    unawaited(openSeries(ref, source.sourceId, source.seriesKey));
    final err = await followed;
    if (!mounted) return;
    if (err == null) {
      glassFire(ref, HapticEvent.followAdd);
      _toast(GlassToastSpec('Added ${item.title} to your library', kind: GlassToastKind.success));
    } else {
      glassFire(ref, HapticEvent.error);
      _toast(GlassToastSpec(
        err is ApiError && err.code == 'follow_limit_reached' ? "You're following 1,000 series, the limit for a profile." : "Couldn't follow ${item.title}",
        kind: GlassToastKind.error,
      ),);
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
    glassFire(ref, HapticEvent.undo);
    _announce('Undone. ${item.title} is back on top.');
    // A right swipe on a title of the reader's sources also followed it. Undo takes back the verdict,
    // not the library entry (the series page's own button does that), and says so.
    if (last?.action == SwipeAction.startReading && item.openTarget != null) _toast(GlassToastSpec('Undone. ${item.title} stays in your library.'));
  }

  Future<void> _how() => showGlassAlert<void>(
        context,
        title: 'How this works',
        body: 'Swipe a card left to pass, right to start reading, or up if you have already read it elsewhere; the buttons do the same. '
            'Every swipe teaches the deck what to deal next. A title on one of your sources is added to your library and opened; any other is saved for later. '
            'Undo takes back your last swipe. Refine changes your answers whenever you like.',
        actions: const [GlassAlertAction<void>('Got it', role: GlassAlertRole.cancel)],
      );

  @override
  Widget build(BuildContext context) {
    final margin = GlassFrame.screenMargin(context);
    final deck = ref.watch(deckControllerProvider);
    final iv = ref.watch(interviewControllerProvider);
    final ctl = ref.read(interviewControllerProvider.notifier);
    final offline = ref.watch(glassOfflineProvider) || ref.watch(sessionOfflineProvider) || !(ref.watch(deviceOnlineProvider).valueOrNull ?? true);
    ref.listen<int>(swipeOutboxProvider.select((s) => s.failureSerial), (prev, next) {
      if (next > (prev ?? 0)) _toast(const GlassToastSpec("Some swipes haven't saved yet. We'll keep trying.", kind: GlassToastKind.warning));
    });

    return GlassScaffold(
      title: 'Discover for me',
      largeTitle: false,
      slivers: const [],
      leading: GlassLeading.back,
      trailing: [
        if (!iv.open) GlassBarAction(id: 'refine', label: 'Refine', glyph: GlassGlyph28.listChecks, onPress: ctl.open),
      ],
      overflow: [
        GlassMenuEntry(label: 'How this works', onSelected: () => unawaited(_how())),
        GlassMenuEntry(label: 'Refine your answers', onSelected: ctl.open),
      ],
      bodyBuilder: (context, insets, offset) {
        final Widget body;
        if (iv.open) {
          body = _Scrolling(margin: margin, child: GlassInterviewFlow(view: iv));
        } else if (iv.loading && iv.data == null) {
          body = const Center(child: GlassSkeleton(width: 280, height: 420, radius: 28));
        } else if (iv.showIntro) {
          body = _Scrolling(margin: margin, child: GlassInterviewIntro(total: iv.data?.total ?? 0));
        } else {
          body = _deckBody(context, deck, iv, offline: offline, margin: margin);
        }
        return Padding(padding: EdgeInsets.only(top: insets.top, bottom: insets.bottom), child: body);
      },
    );
  }

  Widget _deckBody(BuildContext context, DeckState deck, InterviewView iv, {required bool offline, required double margin}) {
    final reduced = ref.watch(glassReducedProvider);
    final retry = ref.read(deckControllerProvider.notifier).retry;
    final network = deck.failure is NetworkError || deck.failure is TimeoutError;

    if (deck.queue.isEmpty) {
      if (deck.loading && deck.failure == null) return const Center(child: GlassSkeleton(width: 280, height: 420, radius: 28));
      final String title, line;
      final String? action;
      final VoidCallback? onAction;
      if (deck.failure != null && (offline || network)) {
        title = "You're offline";
        line = 'The deck needs a connection to deal. Swipes you have made are kept and go out when you are back.';
        action = 'Try again';
        onAction = () => unawaited(retry());
      } else if (deck.failure != null) {
        title = "Couldn't deal the deck";
        line = 'Something went wrong asking the server. Your swipes so far are safe.';
        action = 'Try again';
        onAction = () => unawaited(retry());
      } else {
        title = deck.exhausted ? "You've seen everything" : 'Nothing new right now';
        line = deck.unavailableReason != null
            ? 'The catalogue is out of reach: ${deck.unavailableReason}'
            : 'Refine your answers to widen the picks, or check back a bit later.';
        action = 'Refine';
        onAction = ref.read(interviewControllerProvider.notifier).open;
      }
      return _Scrolling(
        margin: margin,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Semantics(header: true, liveRegion: deck.failure != null, child: GlassText(title, role: gt.typeTitle2)),
          const SizedBox(height: 8),
          GlassText(line, role: gt.typeBody, color: gt.colorLabel2),
          const SizedBox(height: 20),
          Align(alignment: Alignment.centerLeft, child: GlassButton(label: action, variant: GlassButtonVariant.primary, onPressed: onAction)),
          if (deck.failure == null)
            Align(alignment: Alignment.centerLeft, child: GlassButton(label: 'Try again', variant: GlassButtonVariant.plain, onPressed: () => unawaited(retry()))),
        ],),
      );
    }

    final top = deck.top;
    final swipeable = top is CardEntry;
    final width = MediaQuery.sizeOf(context).width;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (offline)
        Padding(padding: EdgeInsets.fromLTRB(margin, 0, margin, 8), child: const GlassInlineNotice(message: 'Offline. Swipes are kept and sync when you are back.'))
      else if (deck.failure != null)
        Padding(
          padding: EdgeInsets.fromLTRB(margin, 0, margin, 8),
          child: GlassInlineNotice(message: "Couldn't load more titles.", variant: GlassNoticeVariant.warning, actionLabel: 'Try again', onAction: () => unawaited(retry())),
        )
      else if (deck.unavailableReason != null)
        Padding(padding: EdgeInsets.fromLTRB(margin, 0, margin, 8), child: GlassInlineNotice(message: 'The catalogue is out of reach: ${deck.unavailableReason}', variant: GlassNoticeVariant.warning)),
      Expanded(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: margin, vertical: 4),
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
                  if (d != null) glassFire(ref, HapticEvent.select);
                },
                onSwiped: _onSwiped,
                stampBuilder: (context, d) => GlassDeckStamp(direction: d),
                cardBuilder: (context, e, isTop) => switch (e) {
                  CardEntry() => GlassDeckCard(item: e.item, top: isTop),
                  QuestionEntry() => GlassQuestionCard(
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
        padding: const EdgeInsets.only(top: 10),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          GlassIconButton(icon: GlassButtonIcon.glyph(GlassGlyph28.arrowCounterClockwise), label: 'Undo', onPressed: deck.canUndo ? _undo : null, disabledReason: 'Nothing to undo'),
          const SizedBox(width: 12),
          GlassIconButton(
            kind: GlassIconButtonKind.nav,
            icon: GlassButtonIcon.glyph(GlassGlyph.x),
            label: kVerdictLabels[SwipeDirection.left]!,
            onPressed: swipeable ? () => _throw(SwipeDirection.left) : null,
          ),
          const SizedBox(width: 12),
          GlassIconButton(
            kind: GlassIconButtonKind.nav,
            icon: GlassButtonIcon.glyph(GlassGlyph.check),
            label: kVerdictLabels[SwipeDirection.up]!,
            onPressed: swipeable ? () => _throw(SwipeDirection.up) : null,
          ),
          const SizedBox(width: 12),
          GlassButton(
            label: kVerdictLabels[SwipeDirection.right]!,
            variant: GlassButtonVariant.primary,
            icon: GlassButtonIcon.glyph(GlassGlyph.play),
            onPressed: swipeable ? () => _throw(SwipeDirection.right) : null,
          ),
        ],),
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(margin, 6, margin, 0),
        child: GlassText(
          'Left to pass · up if read · right to start${iv.data == null ? '' : ' · ${iv.progressLabel} answered'}',
          role: gt.typeFootnote,
          color: gt.colorLabel3,
          textAlign: TextAlign.center,
        ),
      ),
    ],);
  }
}

/// A body that scrolls when it has to (the interview on a small screen, a notice).
class _Scrolling extends StatelessWidget {
  const _Scrolling({required this.margin, required this.child});
  final double margin;
  final Widget child;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(margin, 12, margin, 24),
        child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560), child: child)),
      );
}
