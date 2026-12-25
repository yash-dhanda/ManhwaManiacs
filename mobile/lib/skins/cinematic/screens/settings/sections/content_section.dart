import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:manhwamaniacs/features/downloads/providers/mature_gate_provider.dart';
import 'package:manhwamaniacs/features/reading_widget/reading_widget.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/settings/settings_kit.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/shared/mature_gate_switch.dart';
import 'package:manhwamaniacs/skins/contract.g.dart';

/// Content (cinematic 8.30.2 row 8): the 18+ switch with its certificate, 18+ series in the iPhone widget, and pinned sources.
class ContentSection extends ConsumerWidget {
  const ContentSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const JumpRow(id: 'mature', child: MatureGateSwitch.settings()),
        if ((ref.watch(readingWidgetAvailableProvider).valueOrNull ?? false) && ref.watch(matureGateOpenProvider))
          switchRow(
            'widget-mature',
            'Show 18+ series in the widget',
            ref.watch(readingWidgetMatureProvider),
            ref.read(readingWidgetMatureProvider.notifier).set,
            description: 'The Continue reading widget on your home screen. Others can see it.',
          ),
        SettingsLinkRow(id: 'pinned-sources', label: 'Manage pinned sources', onTap: () => unawaited(Future<void>.sync(() => context.go(Routes.sources())))),
      ],);
}
