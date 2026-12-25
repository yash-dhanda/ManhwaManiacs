import Flutter
import ImageIO
import UIKit
import WidgetKit

/// Hands the series being read to the home screen widget: `reading/series.json` and one small JPEG per cover in the
/// container both share. `ContinueReadingWidget.swift` reads them.
final class ReadingWidgetBridge {
  static let shared = ReadingWidgetBridge()
  private var channel: FlutterMethodChannel?
  private let queue = DispatchQueue(label: "mm.reading-widget", qos: .utility)
  private var backgroundTask = UIBackgroundTaskIdentifier.invalid

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "mm/reading_widget", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "available":
        if #available(iOS 17.0, *) {
          result(AppGroup.container != nil)
        } else {
          result(false)
        }
      case "update":
        let arguments = call.arguments as? [String: Any]
        let series = arguments?["series"] as? [[String: Any]] ?? []
        self?.queue.async {
          self?.write(series)
          DispatchQueue.main.async { result(nil) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel

    if AppGroup.container != nil {
      NotificationCenter.default.addObserver(
        self, selector: #selector(didEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
    }
  }

  private func write(_ series: [[String: Any]]) {
    guard let folder = AppGroup.container?.appendingPathComponent("reading", isDirectory: true) else { return }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    var covers: Set<String> = []
    var rows: [[String: Any]] = []
    for entry in series {
      var row = entry
      row.removeValue(forKey: "cover")
      if let path = entry["cover"] as? String, let name = saveCover(path, in: folder) {
        row["cover"] = name
        covers.insert(name)
      }
      rows.append(row)
    }

    let list: [String: Any] = ["series": rows]
    let file = folder.appendingPathComponent("series.json")
    guard
      JSONSerialization.isValidJSONObject(list),
      let data = try? JSONSerialization.data(withJSONObject: list, options: [.sortedKeys])
    else { return }
    if (try? Data(contentsOf: file)) != data {
      do {
        try data.write(to: file, options: .atomic)
      } catch {
        return
      }
      if #available(iOS 14.0, *) {
        WidgetCenter.shared.reloadTimelines(ofKind: "ContinueReading")
      }
    }

    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    for name in names where name.hasSuffix(".jpg") && !covers.contains(name) {
      try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
    }
  }

  /// The cover at widget size, decoded small from the start. The app's cover cache gives every picture its own file
  /// name, so a name that is here already is the same picture.
  private func saveCover(_ path: String, in folder: URL) -> String? {
    let source = URL(fileURLWithPath: path)
    let name = source.deletingPathExtension().lastPathComponent + ".jpg"
    let target = folder.appendingPathComponent(name)
    if FileManager.default.fileExists(atPath: target.path) { return name }

    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 480,
    ]
    guard
      let image = CGImageSourceCreateWithURL(source as CFURL, nil),
      let small = CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary),
      let jpeg = UIImage(cgImage: small).jpegData(compressionQuality: 0.8)
    else { return nil }
    do {
      try jpeg.write(to: target, options: .atomic)
      return name
    } catch {
      return nil
    }
  }

  /// Room for the last page to be saved and the new list to arrive before iOS suspends the app.
  @objc private func didEnterBackground() {
    endBackgroundTask()
    backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "reading-widget") { [weak self] in
      self?.endBackgroundTask()
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
      self?.endBackgroundTask()
    }
  }

  private func endBackgroundTask() {
    guard backgroundTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(backgroundTask)
    backgroundTask = .invalid
  }
}
