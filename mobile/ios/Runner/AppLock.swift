import Flutter
import Foundation

/// Face ID, Touch ID or the passcode for the app's own lock.
final class AppLock {
  static let shared = AppLock()
  private var channel: FlutterMethodChannel?

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "mm/app_lock", binaryMessenger: messenger)
    channel.setMethodCallHandler { _, result in result(FlutterMethodNotImplemented) }
    self.channel = channel
  }
}
