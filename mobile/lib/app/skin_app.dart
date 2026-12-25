import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/app/display/high_refresh_rate.dart';
import 'package:manhwamaniacs/app/skin_boot_check.dart';
import 'package:manhwamaniacs/app/switch_skin.dart';
import 'package:manhwamaniacs/core/error/error_reporter.dart';
import 'package:manhwamaniacs/core/network/interceptors/app_version_interceptor.dart';
import 'package:manhwamaniacs/core/platform/app_icon_switcher.dart';
import 'package:manhwamaniacs/features/downloads/providers/downloads_lifecycle_gate.dart';
import 'package:manhwamaniacs/features/reader/providers/private_reading_provider.dart';
import 'package:manhwamaniacs/features/reading_widget/reading_widget_gate.dart';
import 'package:manhwamaniacs/features/updates/providers/chapter_notices_provider.dart';
import 'package:manhwamaniacs/shared/providers/core_providers.dart';
import 'package:manhwamaniacs/skins/cinematic/cinematic_skin.dart';
import 'package:manhwamaniacs/skins/skin_audio.dart';
import 'package:manhwamaniacs/skins/skins.dart';

/// The app root for every skin: the skin owns theme, router, overlay style and wrapper.
class SkinApp extends ConsumerStatefulWidget {
  const SkinApp({super.key});

  @override
  ConsumerState<SkinApp> createState() => _SkinAppState();
}

class _SkinAppState extends ConsumerState<SkinApp> {
  @override
  void initState() {
    super.initState();
    appErrorReporter
      ..route = _currentPath
      ..send = _sendErrors;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) SkinRestartTiming.logFirstFrame(ref.read(sharedPrefsProvider));
    });
  }

  // A private chapter's address does not leave the phone with an error report.
  String _currentPath() => mounted && !ref.read(privateReadingProvider) ? ref.read(skinRouterProvider).routerDelegate.currentConfiguration.uri.path : '';

  Future<bool> _sendErrors(List<Map<String, Object>> errors) async {
    if (!mounted || ref.read(authTokenStoreProvider).token == null) return false;
    final dio = ref.read(dioProvider);
    final skin = ref.read(skinIdProvider).name;
    final version = await installedAppVersion() ?? '';
    await dio.post<void>(
      '/system/client-errors',
      data: {'version': version, 'platform': ErrorReporter.platformLabel(), 'skin': skin, 'errors': errors},
    );
    return true;
  }

  @override
  void dispose() {
    // A restart mounts the new root first, which has already bound itself.
    if (appErrorReporter.send == _sendErrors) appErrorReporter.send = null;
    if (appErrorReporter.route == _currentPath) appErrorReporter.route = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final skin = ref.watch(skinProvider);
    final router = ref.watch(skinRouterProvider);
    // Keeps the window's display-mode preference in step with the user's setting.
    ref.watch(highRefreshRateSyncProvider);
    // Binds SkinAudio to the running skin and the active (user, profile) from the first frame, and rebinds on a
    // switch: every cue site plays through SkinAudio.instance, which stays silent until bound.
    ref.watch(skinAudioProvider);
    // iPhone notices: what the background check needs, and the page a tapped one opens.
    ref.watch(chapterNoticesSyncProvider);
    ref.watch(chapterNoticeTapProvider);
    final themed = skin.theme(ref);

    return MaterialApp.router(
      title: 'ManhwaManiacs',
      debugShowCheckedModeBanner: false,
      theme: themed,
      darkTheme: themed,
      routerConfig: router,
      scrollBehavior: skin is CinematicSkin ? skin.scrollBehavior : null,
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: skin.overlayStyle(ref),
        child: AppIconPauseListener(
          child: DownloadsLifecycleGate(
            child: ReadingWidgetGate(
              child: SkinBootCheck(child: skin.wrap(context, child ?? const SizedBox.shrink())),
            ),
          ),
        ),
      ),
    );
  }
}
