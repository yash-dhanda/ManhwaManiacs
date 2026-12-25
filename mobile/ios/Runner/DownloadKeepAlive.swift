import ActivityKit
import AVFoundation
import Flutter
import Foundation
import UIKit

/// Keeps a running download going while the app is off screen, and shows it on the lock screen.
///
/// iOS lets an app run in the background for as long as it plays sound, so a silent loop plays while Dart has chapters
/// to save. It mixes with other apps: their music is neither stopped nor turned down.
final class DownloadKeepAlive {
  static let shared = DownloadKeepAlive()
  private var channel: FlutterMethodChannel?
  private var player: AVAudioPlayer?
  private var timer: Timer?
  private var handover = UIBackgroundTaskIdentifier.invalid

  /// Dart wants the app kept alive.
  private var running = false
  /// iOS is really letting it run; what Dart was last told.
  private var alive = false
  /// The app's own narration: "playing", "paused" or "none".
  private var narration = "none"
  /// The session as it was before the silent loop took it over; nil while it has not.
  private var before: (category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions)?
  /// An `Activity<DownloadActivityAttributes>`; untyped because the app still supports iOS 13.
  private var activity: Any?

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "mm/download_keep_alive", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
    self.channel = channel

    // Left behind by a run that was killed.
    endActivities {}

    let center = NotificationCenter.default
    // A call or another app took the sound, the system's audio restarted, or something in this app changed the session.
    for name in [
      AVAudioSession.interruptionNotification,
      AVAudioSession.mediaServicesWereResetNotification,
      AVAudioSession.routeChangeNotification,
    ] {
      center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in self?.disturbed(note) }
    }
    // Before Dart hears of the return, so the session is free again when a soundscape resumes.
    center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
      self?.stop()
    }
    center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
      let ended = DispatchSemaphore(value: 0)
      self?.endActivities { ended.signal() }
      _ = ended.wait(timeout: .now() + 2)
    }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "begin":
      narration = call.arguments as? String ?? "none"
      running = true
      hold()
      alive = play()
      if alive { release() }
      timer?.invalidate()
      timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.check() }
      result(alive)
    case "narration":
      narration = call.arguments as? String ?? "none"
      checkSoon()
      result(nil)
    case "end":
      stop()
      result(nil)
    case "show":
      if let args = call.arguments as? [String: Any] { show(args) }
      result(nil)
    case "hide":
      endActivities { DispatchQueue.main.async { result(nil) } }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Staying alive

  private func disturbed(_ note: Notification) {
    guard running else { return }
    if note.name == AVAudioSession.mediaServicesWereResetNotification { player = nil }
    let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
    if type == AVAudioSession.InterruptionType.began.rawValue { player?.pause() }
    checkSoon()
  }

  /// In a second: by then the narration has reacted too, and Dart has said whether it still plays.
  private func checkSoon() {
    guard running else { return }
    hold()
    timer?.fireDate = Date().addingTimeInterval(5)
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.check() }
  }

  private func check() {
    guard running else { return }
    let now = play()
    if now { release() }
    guard now != alive else { return }
    alive = now
    channel?.invokeMethod("alive", arguments: now)
  }

  /// Makes sure the silent loop plays, and says whether it does.
  private func play() -> Bool {
    let session = AVAudioSession.sharedInstance()
    if narration == "playing" {
      giveBack()
    } else if narration == "paused", !isOurs(session), session.category == .playback, !session.isOtherAudioPlaying {
      // The paused narration keeps the session, and with it its lock screen buttons.
    } else {
      do {
        if !isOurs(session) || before == nil {
          before = (session.category, session.mode, session.categoryOptions)
          try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        }
        if player?.isPlaying != true { try session.setActive(true) }
      } catch {
        return false
      }
    }
    if player == nil {
      player = try? AVAudioPlayer(data: Self.silence(), fileTypeHint: AVFileType.wav.rawValue)
      player?.numberOfLoops = -1
    }
    guard let player = player else { return false }
    return player.isPlaying || player.play()
  }

  private func isOurs(_ session: AVAudioSession) -> Bool {
    session.category == .playback && session.categoryOptions.contains(.mixWithOthers) && !session.categoryOptions.contains(.duckOthers)
  }

  /// Puts the session back as it was found, unless something else in the app has set it since.
  private func giveBack(deactivate: Bool = false) {
    guard let was = before else { return }
    before = nil
    let session = AVAudioSession.sharedInstance()
    guard isOurs(session) else { return }
    if deactivate { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
    try? session.setCategory(was.category, mode: was.mode, options: was.options)
  }

  private func stop() {
    guard running else { return }
    running = false
    alive = false
    timer?.invalidate()
    timer = nil
    player?.stop()
    player = nil
    giveBack(deactivate: true)
    release()
  }

  /// Time from iOS to get the loop going, or to come back after a call.
  private func hold() {
    guard handover == .invalid else { return }
    handover = UIApplication.shared.beginBackgroundTask(withName: "downloads") { [weak self] in self?.release() }
  }

  private func release() {
    guard handover != .invalid else { return }
    UIApplication.shared.endBackgroundTask(handover)
    handover = .invalid
  }

  /// Ten seconds of nothing as a WAV file: 8 kHz, 16 bits, one channel.
  private static func silence() -> Data {
    let rate: UInt32 = 8000
    let size: UInt32 = rate * 2 * 10
    var wav = Data()
    func put<T: FixedWidthInteger>(_ value: T) {
      withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
    }
    wav.append(contentsOf: Array("RIFF".utf8))
    put(size + 36)
    wav.append(contentsOf: Array("WAVEfmt ".utf8))
    put(UInt32(16))
    put(UInt16(1))
    put(UInt16(1))
    put(rate)
    put(rate * 2)
    put(UInt16(2))
    put(UInt16(16))
    wav.append(contentsOf: Array("data".utf8))
    put(size)
    wav.append(Data(count: Int(size)))
    return wav
  }

  // MARK: - Live Activity

  /// The first call of a run starts it, which iOS only allows while the app is on screen; the rest update it.
  private func show(_ args: [String: Any]) {
    guard #available(iOS 16.2, *) else { return }
    let state = DownloadActivityAttributes.ContentState(
      title: args["title"] as? String ?? "",
      chapter: args["chapter"] as? String ?? "",
      chaptersDone: args["done"] as? Int ?? 0,
      chaptersTotal: args["total"] as? Int ?? 0,
      progress: args["progress"] as? Double ?? 0,
      paused: args["paused"] as? Bool ?? false
    )
    // Dart sends at least once a minute, so older than this means the app is no longer running.
    let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(150))
    if let shown = activity as? Activity<DownloadActivityAttributes> {
      Task { await shown.update(content) }
    } else if ActivityAuthorizationInfo().areActivitiesEnabled,
      let started = try? Activity.request(attributes: DownloadActivityAttributes(), content: content, pushType: nil) {
      activity = started
    }
  }

  private func endActivities(then done: @escaping () -> Void) {
    activity = nil
    guard #available(iOS 16.2, *) else { return done() }
    // Listed now, so a run that starts next is not ended with them.
    let old = Activity<DownloadActivityAttributes>.activities
    guard !old.isEmpty else { return done() }
    Task.detached {
      for one in old { await one.end(nil, dismissalPolicy: .immediate) }
      done()
    }
  }
}
