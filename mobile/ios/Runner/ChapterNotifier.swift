import Flutter
import Foundation

/// Looks for new chapters in the background and posts a notification for them.
final class ChapterNotifier {
  static let shared = ChapterNotifier()
  private var channel: FlutterMethodChannel?

  /// iOS only accepts this before the app has finished launching.
  func registerBackgroundTask() {}

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "mm/chapter_notifier", binaryMessenger: messenger)
    channel.setMethodCallHandler { _, result in result(FlutterMethodNotImplemented) }
    self.channel = channel
  }
}
