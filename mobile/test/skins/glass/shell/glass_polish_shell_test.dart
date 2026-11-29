import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/skins/glass/primitives/badge.dart';
import 'package:manhwamaniacs/skins/glass/primitives/glass_button.dart';
import 'package:manhwamaniacs/skins/glass/primitives/glyphs.dart';
import 'package:manhwamaniacs/skins/glass/shell/bar_icon.dart';

import '../../../screenshots/support/shot_harness.dart';
import '../primitives/support.dart';
import 'shell_rig.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets('the top row has no profile orb: it only duplicated the You tab, whose long press already switches profiles', (t) async {
    final handle = t.ensureSemantics();
    await pumpGlassShell(t, start: '/dev/glass/shell');
    expect(find.bySemanticsLabel('Profile and settings'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('^You, tab')), findsOneWidget);
    handle.dispose();
  });

  testWidgets('a count badge sits inside its bar icon\'s 44 px circle, never on the pill\'s edge', (t) async {
    await t.pumpWidget(primHost(Center(child: GlassBarIcon(icon: GlassButtonIcon.glyph(GlassGlyph.bellSimple), label: 'Updates', onPressed: () {}, badge: 12))));
    await t.pump();
    final icon = t.getRect(find.byType(GlassBarIcon));
    final badge = t.getRect(find.byType(GlassBadge));
    expect(icon.size, const Size(44, 44));
    expect(icon.contains(badge.topLeft) && icon.contains(badge.bottomRight - const Offset(0.01, 0.01)), isTrue, reason: 'badge $badge inside icon $icon');
    // Inside the circle, not just inside its square: the badge's far corner is within the radius.
    final far = badge.topRight + Offset(-badge.height / 4, badge.height / 4);
    expect((far - icon.center).distance, lessThanOrEqualTo(22.0 + 0.5));
  });
}
