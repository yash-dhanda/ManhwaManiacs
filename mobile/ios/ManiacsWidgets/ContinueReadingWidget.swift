import SwiftUI
import UIKit
import WidgetKit

/// `reading/series.json` as `ReadingWidgetBridge.swift` writes it.
struct ReadingList: Decodable {
  struct Series: Decodable {
    var title: String
    var chapter: String
    var progress: Double
    var link: String
    var cover: String?
  }

  var series: [Series]
}

struct ContinueReadingEntry: TimelineEntry {
  struct Item {
    let title: String
    let chapter: String
    let progress: Double
    let link: URL?
    let cover: UIImage?
  }

  let date: Date
  /// nil when there is no shared container, or the app has not written to it yet.
  let items: [Item]?

  static func load() -> ContinueReadingEntry {
    guard
      let folder = AppGroup.container?.appendingPathComponent("reading", isDirectory: true),
      let data = try? Data(contentsOf: folder.appendingPathComponent("series.json")),
      let list = try? JSONDecoder().decode(ReadingList.self, from: data)
    else { return ContinueReadingEntry(date: Date(), items: nil) }
    let items = list.series.map { series in
      Item(
        title: series.title,
        chapter: series.chapter,
        progress: min(max(series.progress, 0), 1),
        link: URL(string: series.link),
        cover: series.cover.flatMap { UIImage(contentsOfFile: folder.appendingPathComponent($0).path) }
      )
    }
    return ContinueReadingEntry(date: Date(), items: items)
  }
}

struct ContinueReadingProvider: TimelineProvider {
  func placeholder(in context: Context) -> ContinueReadingEntry { ContinueReadingEntry(date: Date(), items: nil) }

  func getSnapshot(in context: Context, completion: @escaping (ContinueReadingEntry) -> Void) {
    completion(.load())
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<ContinueReadingEntry>) -> Void) {
    completion(Timeline(entries: [.load()], policy: .never))
  }
}

/// The Cinematic skin's `tokens.g.dart`: ink100, ink80, spot.
private enum Cine {
  static let ink = Color(red: 0xF3 / 255.0, green: 0xF0 / 255.0, blue: 0xE8 / 255.0)
  static let inkSoft = Color(red: 0xC9 / 255.0, green: 0xC6 / 255.0, blue: 0xBE / 255.0)
  static let spot = Color(red: 0xF4 / 255.0, green: 0xD0 / 255.0, blue: 0x3F / 255.0)
}

/// A cover filling the frame it is given, cropped from the bottom. In the tinted and clear home screens it stays a
/// picture, without its colours.
private struct CoverView: View {
  let image: UIImage

  var body: some View {
    Color.clear
      .overlay(alignment: .top) {
        if #available(iOS 18.0, *) {
          Image(uiImage: image).resizable().widgetAccentedRenderingMode(.desaturated).scaledToFill()
        } else {
          Image(uiImage: image).resizable().scaledToFill()
        }
      }
      .clipped()
      .accessibilityHidden(true)
  }
}

private struct ProgressRule: View {
  let progress: Double

  var body: some View {
    Rectangle()
      .fill(Cine.ink.opacity(0.3))
      .overlay {
        Rectangle()
          .fill(Cine.spot)
          .scaleEffect(x: progress, y: 1, anchor: .leading)
          .widgetAccentable()
      }
      .frame(height: 2)
      .accessibilityHidden(true)
  }
}

/// Title, chapter and the progress line.
private struct SeriesText: View {
  let item: ContinueReadingEntry.Item
  let titleSize: CGFloat
  let titleLines: Int

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(item.title)
        .font(.system(size: titleSize, weight: .semibold, design: .serif))
        .foregroundStyle(Cine.ink)
        .lineLimit(titleLines)
      if !item.chapter.isEmpty {
        Text(item.chapter)
          .font(.system(size: 12))
          .foregroundStyle(Cine.inkSoft)
          .lineLimit(1)
      }
      ProgressRule(progress: item.progress)
        .padding(.top, 2)
    }
    .accessibilityElement(children: .combine)
  }
}

struct ContinueReadingView: View {
  @Environment(\.widgetFamily) private var family
  @Environment(\.widgetRenderingMode) private var renderingMode
  @Environment(\.showsWidgetContainerBackground) private var showsBackground

  let entry: ContinueReadingEntry

  /// The tinted and clear home screens and StandBy take the background away, and the cover with it.
  private var coverIsBackground: Bool { renderingMode == .fullColor && showsBackground }

  var body: some View {
    content
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .containerBackground(for: .widget) { background }
  }

  @ViewBuilder private var content: some View {
    if let items = entry.items, let first = items.first {
      switch family {
      case .systemMedium:
        medium(Array(items.prefix(3)))
      case .accessoryRectangular:
        SeriesText(item: first, titleSize: 15, titleLines: 1)
          .widgetURL(first.link)
      default:
        small(first)
          .widgetURL(first.link)
      }
    } else {
      Text(entry.items == nil ? "Open the app once to fill this." : "Nothing in progress. Open the app and pick something to read.")
        .font(.system(size: family == .accessoryRectangular ? 12 : 14, design: .serif))
        .foregroundStyle(Cine.ink)
        .minimumScaleFactor(0.8)
    }
  }

  private func small(_ item: ContinueReadingEntry.Item) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      if !coverIsBackground, let cover = item.cover {
        CoverView(image: cover)
          .aspectRatio(2.0 / 3.0, contentMode: .fit)
      }
      Spacer(minLength: 0)
      SeriesText(item: item, titleSize: 16, titleLines: 2)
    }
  }

  private func medium(_ items: [ContinueReadingEntry.Item]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(items.indices, id: \.self) { index in
        if let link = items[index].link {
          Link(destination: link) { row(items[index], alone: items.count == 1) }
        } else {
          row(items[index], alone: items.count == 1)
        }
      }
    }
  }

  private func row(_ item: ContinueReadingEntry.Item, alone: Bool) -> some View {
    HStack(spacing: 12) {
      if let cover = item.cover {
        CoverView(image: cover)
          .aspectRatio(2.0 / 3.0, contentMode: .fit)
      }
      SeriesText(item: item, titleSize: alone ? 20 : 14, titleLines: alone ? 3 : 1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxHeight: .infinity)
  }

  @ViewBuilder private var background: some View {
    if family == .systemSmall, let cover = entry.items?.first?.cover {
      CoverView(image: cover)
        .overlay {
          LinearGradient(
            stops: [
              .init(color: .black.opacity(0.1), location: 0.2),
              .init(color: .black.opacity(0.75), location: 0.6),
              .init(color: .black.opacity(0.95), location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
          )
        }
        .background(Color.black)
    } else {
      Color.black
    }
  }
}

struct ContinueReadingWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "ContinueReading", provider: ContinueReadingProvider()) { entry in
      ContinueReadingView(entry: entry)
    }
    .configurationDisplayName("Continue reading")
    .description("The series you are in the middle of.")
    .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
  }
}
