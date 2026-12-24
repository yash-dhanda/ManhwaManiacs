import ActivityKit
import Foundation

/// The running downloads as the lock screen and the Dynamic Island show them.
@available(iOS 16.2, *)
struct DownloadActivityAttributes: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    /// What is being saved now, for example "Tower of Dawn · Chapter 12".
    var title: String
    var chaptersDone: Int
    var chaptersTotal: Int
    /// 0...1 over the whole run.
    var progress: Double
    var paused: Bool
  }
}
