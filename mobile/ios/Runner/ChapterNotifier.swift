import BackgroundTasks
import Flutter
import Foundation
import Security
import UIKit
import UserNotifications

/// Looks for new chapters in the background and posts a notification for them. The app has no push (free signing), so iOS
/// wakes it when it sees fit and it asks the server itself. Dart twin: `chapter_notices_provider.dart`.
final class ChapterNotifier: NSObject, UNUserNotificationCenterDelegate {
  static let shared = ChapterNotifier()

  private enum Key {
    static let server = "mm.notices.server"
    static let titles = "mm.notices.titles"
    static let muted = "mm.notices.muted"
    static let last = "mm.notices.last"
  }

  private static let tokenItem: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "mm.chapter_notifier",
    kSecAttrAccount as String: "token",
  ]

  private let defaults = UserDefaults.standard
  private var channel: FlutterMethodChannel?

  /// The notification tapped last, until Dart takes it: the app may still be starting.
  private var tap: [String: String]?

  /// Read at run time: a sideloading tool may rename it along with the bundle id.
  private var taskId: String? {
    (Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])?.first
  }

  /// iOS only accepts this before the app has finished launching.
  func registerBackgroundTask() {
    // Set this early so the tap that starts the app is delivered. No plugin here uses the delegate.
    UNUserNotificationCenter.current().delegate = self
    guard let id = taskId else { return }
    BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { [weak self] task in
      self?.run(task)
    }
    NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
    ) { [weak self] _ in
      self?.schedule()
    }
  }

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "mm/chapter_notifier", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "requestPermission":
      UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
        DispatchQueue.main.async { result(granted) }
      }
    case "allowed":
      UNUserNotificationCenter.current().getNotificationSettings { settings in
        let allowed = settings.authorizationStatus != .denied
        DispatchQueue.main.async { result(allowed) }
      }
    case "openSettings":
      if let url = URL(string: UIApplication.openSettingsURLString) {
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
      }
      result(nil)
    case "configure":
      if let baseUrl = args["baseUrl"] as? String, let profile = args["profileId"] as? Int,
        let token = args["token"] as? String
      {
        defaults.set(["baseUrl": baseUrl, "profileId": String(profile)], forKey: Key.server)
        saveToken(token)
      }
      result(nil)
    case "series":
      defaults.set(args["titles"] as? [String: String] ?? [:], forKey: Key.titles)
      defaults.set(args["muted"] as? [Int] ?? [], forKey: Key.muted)
      result(nil)
    case "seen":
      if let id = args["id"] as? Int, credentials() != nil {
        defaults.set(max(id, defaults.integer(forKey: Key.last)), forKey: Key.last)
      }
      result(nil)
    case "clear":
      saveToken(nil)
      for key in [Key.server, Key.titles, Key.muted, Key.last] { defaults.removeObject(forKey: key) }
      if let id = taskId { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id) }
      result(nil)
    case "takeTap":
      result(tap)
      tap = nil
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - The background check

  private func schedule() {
    guard let id = taskId, credentials() != nil else { return }
    let request = BGAppRefreshTaskRequest(identifier: id)
    request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
    try? BGTaskScheduler.shared.submit(request)
  }

  private func run(_ task: BGTask) {
    schedule()
    guard let sent = credentials(), let url = URL(string: sent.baseUrl + "/updates/notifications?unread_only=true")
    else {
      task.setTaskCompleted(success: true)
      return
    }
    var request = URLRequest(url: url, timeoutInterval: 20)
    request.setValue("Bearer " + sent.token, forHTTPHeaderField: "Authorization")
    request.setValue(sent.profileId, forHTTPHeaderField: "X-Profile-Id")
    // Ephemeral: no cookies or answers of this account are left on disk.
    let session = URLSession(configuration: .ephemeral)
    let load = session.dataTask(with: request) { [weak self] data, response, _ in
      guard let self = self, let data = data, (response as? HTTPURLResponse)?.statusCode == 200,
        let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
        // The user may have signed out or changed profile while this ran.
        let now = self.credentials(), now == sent
      else {
        task.setTaskCompleted(success: false)
        return
      }
      self.announce(rows) { task.setTaskCompleted(success: true) }
    }
    // Cancelling calls the handler above, which ends the task.
    task.expirationHandler = { load.cancel() }
    load.resume()
    session.finishTasksAndInvalidate()
  }

  private func announce(_ rows: [[String: Any]], done: @escaping () -> Void) {
    let newest = rows.compactMap { $0["id"] as? Int }.max() ?? 0
    // No mark yet: everything unread is older than the switch, so it only sets the mark.
    let last = defaults.object(forKey: Key.last) as? Int ?? newest
    defaults.set(max(last, newest), forKey: Key.last)
    let notices = chapterNotices(
      rows, after: last,
      titles: defaults.dictionary(forKey: Key.titles) as? [String: String] ?? [:],
      muted: defaults.array(forKey: Key.muted) as? [Int] ?? [])
    let group = DispatchGroup()
    for notice in notices {
      let content = UNMutableNotificationContent()
      content.title = notice.title
      content.body = notice.body
      content.sound = .default
      content.userInfo = ["mmChapter": notice.target]
      group.enter()
      UNUserNotificationCenter.current().add(
        UNNotificationRequest(identifier: notice.id, content: content, trigger: nil)
      ) { _ in group.leave() }
    }
    group.notify(queue: .main, execute: done)
  }

  // MARK: - Taps

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if let target = response.notification.request.content.userInfo["mmChapter"] as? [String: String] {
      DispatchQueue.main.async {
        self.tap = target
        self.channel?.invokeMethod("tapped", arguments: nil)
      }
    }
    completionHandler()
  }

  // MARK: - What Dart handed over

  private struct Credentials: Equatable {
    let baseUrl, profileId, token: String
  }

  private func credentials() -> Credentials? {
    guard let server = defaults.dictionary(forKey: Key.server) as? [String: String],
      let baseUrl = server["baseUrl"], let profileId = server["profileId"], let token = readToken()
    else { return nil }
    return Credentials(baseUrl: baseUrl, profileId: profileId, token: token)
  }

  private func readToken() -> String? {
    var query = Self.tokenItem
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
      return nil
    }
    return String(data: data, encoding: .utf8)
  }

  private func saveToken(_ token: String?) {
    SecItemDelete(Self.tokenItem as CFDictionary)
    guard let token = token else { return }
    var item = Self.tokenItem
    item[kSecValueData as String] = Data(token.utf8)
    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    SecItemAdd(item as CFDictionary, nil)
  }
}

// MARK: - The rule (compiled on its own, from this line down, by chapter_notices_rule_test.dart)

struct ChapterNotice {
  let id, title, body: String

  /// `source` and `series`, or empty for the summary.
  let target: [String: String]
}

/// One notice per series with unread `rows` newer than `last`, or one summary past four series. `titles` (by followed
/// series id) holds only what may stand on a lock screen: a series missing from it is 18+ or unknown and is not named.
func chapterNotices(
  _ rows: [[String: Any]], after last: Int, titles: [String: String], muted: [Int]
) -> [ChapterNotice] {
  var order: [String] = []
  var groups: [String: [[String: Any]]] = [:]
  for row in rows {
    guard let id = row["id"] as? Int, id > last, let source = row["source_id"] as? String,
      let series = row["series_key"] as? String
    else { continue }
    if let followed = row["followed_series_id"] as? Int, muted.contains(followed) { continue }
    let key = source + "|" + series
    if groups[key] == nil { order.append(key) }
    groups[key, default: []].append(row)
  }
  if order.count > 4 {
    let count = groups.values.reduce(0) { $0 + $1.count }
    return [
      ChapterNotice(
        id: "mm.chapters", title: "New chapters", body: "\(count) new chapters in \(order.count) series", target: [:])
    ]
  }
  let now = ISO8601DateFormatter().string(from: Date())
  return order.map { key in
    let new = groups[key]!
    let first = new[0]
    let title = (first["followed_series_id"] as? Int).flatMap { titles[String($0)] }
    var body = new.count == 1 ? "1 new chapter" : "\(new.count) new chapters"
    if title != nil, new.count == 1, let number = (first["chapter_number"] as? NSNumber)?.doubleValue {
      // Both are UTC in the same ISO form, so they compare as text.
      let locked = (first["locked_until"] as? String ?? "") > now
      body = "Chapter \(String(format: "%g", number)) is \(locked ? "in early access" : "out")"
    }
    return ChapterNotice(
      id: "mm.chapters." + key, title: title ?? "New in your library", body: body,
      target: ["source": first["source_id"] as! String, "series": first["series_key"] as! String])
  }
}
