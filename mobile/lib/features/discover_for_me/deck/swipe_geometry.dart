import 'dart:ui';

/// Where a card can be thrown.
enum SwipeDirection { left, right, up }

/// The thresholds and decisions of the swipe deck, apart from any widget so they can be tested as plain numbers.
abstract final class SwipeGeometry {
  /// A drag past this share of the deck's width commits left or right.
  static const double horizontal = 0.35;

  /// A drag up past this share of its height commits "already read". Shorter than the sideways
  /// throw because a thumb has less room to travel upward.
  static const double up = 0.30;

  /// A release faster than this (logical px per second) commits without reaching the threshold.
  static const double flingVelocity = 700;

  /// A fling also has to have moved this far, so a twitch of the thumb is not a verdict.
  static const double flingMinTravel = 24;

  /// The card's tilt at one full width of sideways travel, in radians.
  static const double maxTilt = 0.35;

  /// How far the stamp leads the threshold: it starts to show at this share of it.
  static const double stampFrom = 0.25;

  /// The direction the card leans and how far along the way to its threshold it is
  /// (1.0 = committed), or no direction at rest.
  static ({SwipeDirection? direction, double progress}) lean(Offset offset, Size size) {
    final sideways = size.width <= 0 ? 0.0 : offset.dx.abs() / (size.width * horizontal);
    final upward = size.height <= 0 || offset.dy >= 0 ? 0.0 : -offset.dy / (size.height * up);
    if (sideways == 0 && upward == 0) return (direction: null, progress: 0);
    if (upward > sideways) return (direction: SwipeDirection.up, progress: upward);
    return (direction: offset.dx < 0 ? SwipeDirection.left : SwipeDirection.right, progress: sideways);
  }

  /// The verdict of a release at [offset] with [velocity] (px per second), or null to snap back.
  static SwipeDirection? commit(Offset offset, Offset velocity, Size size) {
    final l = lean(offset, size);
    if (l.direction != null && l.progress >= 1) return l.direction;
    if (-velocity.dy >= flingVelocity && -velocity.dy > velocity.dx.abs() && -offset.dy >= flingMinTravel) return SwipeDirection.up;
    if (velocity.dx.abs() >= flingVelocity && velocity.dx.abs() >= velocity.dy.abs() && offset.dx.abs() >= flingMinTravel && offset.dx.sign == velocity.dx.sign) {
      return velocity.dx < 0 ? SwipeDirection.left : SwipeDirection.right;
    }
    return null;
  }

  /// Where a card thrown [direction] comes to rest, well past the edge of a deck of [size].
  static Offset exit(SwipeDirection direction, Offset from, Size size) => switch (direction) {
        SwipeDirection.left => Offset(-size.width * 1.4, from.dy),
        SwipeDirection.right => Offset(size.width * 1.4, from.dy),
        SwipeDirection.up => Offset(from.dx, -size.height * 1.3),
      };

  /// Opacity of the stamp at [progress] toward its threshold: absent at rest, full at the threshold.
  static double stampStrength(double progress) => ((progress - stampFrom) / (1 - stampFrom)).clamp(0.0, 1.0);

  static double tilt(Offset offset, Size size) =>
      size.width <= 0 ? 0 : (offset.dx / size.width * maxTilt * 2).clamp(-maxTilt, maxTilt);
}
