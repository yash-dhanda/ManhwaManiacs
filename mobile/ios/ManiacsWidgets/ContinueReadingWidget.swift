import SwiftUI
import WidgetKit

struct ContinueReadingEntry: TimelineEntry {
  let date: Date
}

struct ContinueReadingProvider: TimelineProvider {
  func placeholder(in context: Context) -> ContinueReadingEntry { ContinueReadingEntry(date: .now) }

  func getSnapshot(in context: Context, completion: @escaping (ContinueReadingEntry) -> Void) {
    completion(ContinueReadingEntry(date: .now))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<ContinueReadingEntry>) -> Void) {
    completion(Timeline(entries: [ContinueReadingEntry(date: .now)], policy: .never))
  }
}

struct ContinueReadingWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "ContinueReading", provider: ContinueReadingProvider()) { _ in
      Text("Open the app once to fill this.")
        .containerBackground(.black, for: .widget)
    }
    .configurationDisplayName("Continue reading")
    .description("The series you are in the middle of.")
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}
