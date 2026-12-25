import ActivityKit
import Foundation

/// The running downloads as the lock screen and the Dynamic Island show them.
@available(iOS 16.2, *)
struct DownloadActivityAttributes: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    /// The series being saved now, or "Saving chapters" when its name must not be on the lock screen.
    var title: String
    /// For example "Chapter 12"; empty when the title is hidden.
    var chapter: String
    var chaptersDone: Int
    var chaptersTotal: Int
    /// 0...1 over the whole run.
    var progress: Double
    var paused: Bool
  }
}
