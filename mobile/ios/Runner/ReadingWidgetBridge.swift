import Flutter
import Foundation

/// Hands the series being read to the home screen widget.
final class ReadingWidgetBridge {
  static let shared = ReadingWidgetBridge()
  private var channel: FlutterMethodChannel?

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "mm/reading_widget", binaryMessenger: messenger)
    channel.setMethodCallHandler { _, result in result(FlutterMethodNotImplemented) }
    self.channel = channel
  }
}
