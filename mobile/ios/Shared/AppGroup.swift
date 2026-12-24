import Foundation

/// The container the app and its widgets share.
///
/// The group's name is decided by whoever signs the app: iloader calls it `group.<bundle id>.<team>`, SideStore puts the
/// team after the name below, Xcode keeps it. So it is read from the profile the app was signed with.
enum AppGroup {
  static let declared = "group.com.manhwamaniacs.reader"

  static let identifier: String? = {
    let candidates = profileGroups() + (Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? []) + [declared]
    return candidates.first { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }
  }()

  /// nil when the app was signed without a group: the widget then has nothing to show, and nothing else breaks.
  static var container: URL? {
    identifier.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
  }

  static var defaults: UserDefaults? { identifier.flatMap { UserDefaults(suiteName: $0) } }

  /// The profile is a signed envelope around a plain property list.
  private static func profileGroups() -> [String] {
    guard
      let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
      let data = try? Data(contentsOf: url),
      let start = data.range(of: Data("<?xml".utf8)),
      let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
      let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
      let entitlements = plist["Entitlements"] as? [String: Any]
    else { return [] }
    return entitlements["com.apple.security.application-groups"] as? [String] ?? []
  }
}
