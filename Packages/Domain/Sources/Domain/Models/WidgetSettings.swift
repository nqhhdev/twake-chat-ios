import Foundation

@MainActor
public protocol WidgetSettings: AnyObject {
  var showsPreviews: Bool { get }
  func setShowsPreviews(_ shows: Bool)
}
