import Flutter
import LocalAuthentication
import UIKit

/// Face ID, Touch ID or the passcode for the app's own lock, and the black cover the app switcher
/// shows instead of the page while the lock is on. Dart decides when to lock.
final class AppLock {
  static let shared = AppLock()
  private var channel: FlutterMethodChannel?
  private var covering = false
  private var covers: [UIView] = []
  private var uncoverLater: DispatchWorkItem?
  /// Set while the system asks: its sheet makes the app inactive, and that needs no cover.
  private var asking: LAContext?

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "mm/app_lock", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return result(nil) }
      switch call.method {
      case "support":
        result(self.support())
      case "authenticate":
        self.authenticate(reason: call.arguments as? String ?? "Unlock ManhwaManiacs", result: result)
      case "setCover":
        self.covering = call.arguments as? Bool ?? false
        if !self.covering { self.uncover() }
        result(nil)
      case "uncover":
        self.uncover()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel

    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(willDeactivate(_:)), name: UIScene.willDeactivateNotification, object: nil)
    center.addObserver(self, selector: #selector(didEnterBackground(_:)), name: UIScene.didEnterBackgroundNotification, object: nil)
    center.addObserver(self, selector: #selector(didActivate), name: UIScene.didActivateNotification, object: nil)
  }

  /// `faceId`, `touchId`, `passcode`, or `none` when the phone has no passcode at all.
  private func support() -> String {
    let context = LAContext()
    var error: NSError?
    if !context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error), error?.code == LAError.passcodeNotSet.rawValue {
      return "none"
    }
    guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return "passcode" }
    switch context.biometryType {
    case .faceID: return "faceId"
    case .touchID: return "touchId"
    default: return "passcode"
    }
  }

  /// Answers `ok`, `failed` (a cancel included) or `none` when there is no passcode to ask for.
  private func authenticate(reason: String, result: @escaping FlutterResult) {
    guard asking == nil else { return result("failed") }
    let context = LAContext()
    asking = context
    context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { [weak self] ok, error in
      DispatchQueue.main.async {
        self?.asking = nil
        let noPasscode = (error as NSError?)?.code == LAError.passcodeNotSet.rawValue
        result(ok ? "ok" : (noPasscode ? "none" : "failed"))
      }
    }
  }

  @objc private func willDeactivate(_ note: Notification) {
    if asking == nil { cover(note.object as? UIWindowScene) }
  }

  @objc private func didEnterBackground(_ note: Notification) {
    cover(note.object as? UIWindowScene)
  }

  /// Dart takes the cover away once the lock page is drawn, so the old page never shows for a
  /// moment. If Dart never answers, it goes by itself.
  @objc private func didActivate() {
    guard !covers.isEmpty else { return }
    let work = DispatchWorkItem { [weak self] in self?.uncover() }
    uncoverLater = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
  }

  private func cover(_ scene: UIWindowScene?) {
    uncoverLater?.cancel()
    guard covering, covers.isEmpty, let scene = scene else { return }
    covers = scene.windows.map { window in
      let view = UIView(frame: window.bounds)
      view.backgroundColor = .black
      view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      window.addSubview(view)
      return view
    }
  }

  private func uncover() {
    uncoverLater?.cancel()
    covers.forEach { $0.removeFromSuperview() }
    covers = []
  }
}
