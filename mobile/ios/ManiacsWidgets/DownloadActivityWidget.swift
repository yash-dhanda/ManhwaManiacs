import ActivityKit
import SwiftUI
import WidgetKit

struct DownloadActivityWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
      Text(context.state.title).padding()
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.bottom) { ProgressView(value: context.state.progress) }
      } compactLeading: {
        Image(systemName: "arrow.down.circle")
      } compactTrailing: {
        Text("\(context.state.chaptersDone)/\(context.state.chaptersTotal)")
      } minimal: {
        Image(systemName: "arrow.down.circle")
      }
    }
  }
}
