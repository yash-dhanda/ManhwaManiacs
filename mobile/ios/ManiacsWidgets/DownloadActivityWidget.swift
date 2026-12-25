import ActivityKit
import SwiftUI
import WidgetKit

// The Cinematic look: paper.0, ink.100, ink.60, rule.2 and spot of mobile/lib/skins/cinematic/tokens.g.dart.
private let paper = Color.black
private let ink = Color(red: 0xF3 / 255, green: 0xF0 / 255, blue: 0xE8 / 255)
private let faint = Color(red: 0x9A / 255, green: 0x97 / 255, blue: 0x8F / 255)
private let rule = Color(red: 0x3D / 255, green: 0x3C / 255, blue: 0x38 / 255)
private let spot = Color(red: 0xF4 / 255, green: 0xD0 / 255, blue: 0x3F / 255)

private typealias Downloads = ActivityViewContext<DownloadActivityAttributes>

struct DownloadActivityWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
      VStack(alignment: .leading, spacing: 10) {
        HStack(alignment: .top, spacing: 12) {
          Words(context: context)
          Spacer(minLength: 0)
          Count(context: context).font(.system(size: 20, weight: .bold))
        }
        Bar(progress: context.state.progress)
      }
      .padding(16)
      .activityBackgroundTint(paper)
      .activitySystemActionForegroundColor(ink)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Mark(context: context).font(.system(size: 22, weight: .semibold)).padding(.leading, 4)
        }
        DynamicIslandExpandedRegion(.trailing) {
          Count(context: context).font(.system(size: 17, weight: .bold)).padding(.trailing, 4)
        }
        DynamicIslandExpandedRegion(.center) {
          Words(context: context)
        }
        DynamicIslandExpandedRegion(.bottom) {
          Bar(progress: context.state.progress).padding(.horizontal, 4).padding(.top, 6)
        }
      } compactLeading: {
        Mark(context: context)
      } compactTrailing: {
        Count(context: context).font(.system(size: 13, weight: .semibold))
      } minimal: {
        Mark(context: context)
      }
      .keylineTint(spot)
    }
  }
}

/// Stale: the app was closed or stopped by iOS without a last word.
private func stopped(_ context: Downloads) -> Bool { context.state.paused || context.isStale }

private struct Words: View {
  let context: Downloads

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(context.state.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(ink)
      if stopped(context) {
        Text("Paused. Open the app to continue.").font(.system(size: 13)).foregroundStyle(faint)
      } else if !context.state.chapter.isEmpty {
        Text(context.state.chapter).font(.system(size: 13)).foregroundStyle(faint)
      }
    }
    .lineLimit(1)
  }
}

private struct Count: View {
  let context: Downloads

  var body: some View {
    Text("\(context.state.chaptersDone)/\(context.state.chaptersTotal)")
      .monospacedDigit()
      .foregroundStyle(ink)
      .lineLimit(1)
      .minimumScaleFactor(0.7)
      .accessibilityLabel("\(context.state.chaptersDone) of \(context.state.chaptersTotal) chapters saved")
  }
}

private struct Mark: View {
  let context: Downloads

  var body: some View {
    Image(systemName: stopped(context) ? "pause.fill" : "arrow.down")
      .foregroundStyle(spot)
      .accessibilityLabel(stopped(context) ? "Downloads paused" : "Downloading")
  }
}

private struct Bar: View {
  let progress: Double

  var body: some View {
    GeometryReader { box in
      ZStack(alignment: .leading) {
        Rectangle().fill(rule)
        Rectangle().fill(spot).frame(width: box.size.width * min(max(progress, 0), 1))
      }
    }
    .frame(height: 3)
    .accessibilityHidden(true)
  }
}
