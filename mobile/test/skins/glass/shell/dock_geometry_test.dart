import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/skins/glass/shell/dock_geometry.dart';
import 'package:manhwamaniacs/skins/glass/shell/shell_providers.dart';

void main() {
  const size = Size(390, 844);
  const pad = EdgeInsets.only(bottom: 34);
  final g = GlassDockGeometry.of(size, pad);

  test('dock is 64 tall, 21 from the left and bottom plus safe-bottom', () {
    expect(g.dock.height, 64);
    expect(g.dock.left, 21);
    expect(g.dock.bottom, 844 - 21 - 34);
  });

  test('the dock spans the screen between its 21 px insets and carries search as its last segment', () {
    expect(g.dock.right, 390 - 21);
    expect(g.searchCell.right, g.dock.right);
    expect(g.searchCell.width, 56);
    expect(g.searchCell.height, g.dock.height);
    expect(g.tabsWidth, g.dock.width - 56);
  });

  test('the minimised dock keeps a 50 px search circle 21 from the right edge on the dock line', () {
    expect(g.orb.size, const Size(50, 50));
    expect(g.orb.right, 390 - 21);
    expect(g.orb.bottom, g.dock.bottom);
  });

  test('accessory is 48 tall, 8 above the dock, spanning the dock', () {
    expect(g.accessory.height, 48);
    expect(g.dock.top - g.accessory.bottom, 8);
    expect(g.accessory.left, 21);
    expect(g.accessory.right, g.dock.right);
  });

  test('minimised capsule is 50 tall on the same bottom line', () {
    expect(g.minimised.height, 50);
    expect(g.minimised.bottom, g.dock.bottom);
  });

  test('tabs are four equal cells in order, then the search segment', () {
    final r = [for (final t in GlassTab.values) g.tabRect(t)];
    for (final c in r) {
      expect(c.width, closeTo(g.tabsWidth / 4, 1e-9));
    }
    expect(r[0].left, g.dock.left);
    expect(r[3].right, closeTo(g.searchCell.left, 1e-9));
    expect(g.dropletRect(GlassTab.library).size, const Size(56, 52));
  });
}
