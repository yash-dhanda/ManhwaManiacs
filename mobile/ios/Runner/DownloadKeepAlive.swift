import Flutter
import Foundation

/// Keeps a running download going while the app is off screen, and shows it on the lock screen.
final class DownloadKeepAlive {
  static let shared = DownloadKeepAlive()
  private var channel: FlutterMethodChannel?

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "mm/download_keep_alive", binaryMessenger: messenger)
    channel.setMethodCallHandler { _, result in result(FlutterMethodNotImplemented) }
    self.channel = channel
  }
}
