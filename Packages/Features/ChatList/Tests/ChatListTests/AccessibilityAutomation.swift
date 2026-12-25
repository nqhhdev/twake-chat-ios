import Foundation
import Testing

func turnOnAccessibilityAutomation() throws {
  let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
  let library = try #require(dlopen(root + "/usr/lib/libAccessibility.dylib", RTLD_NOW))
  let symbol = try #require(dlsym(library, "_AXSSetAutomationEnabled"))
  typealias Setter = @convention(c) (Int32) -> Void
  unsafeBitCast(symbol, to: Setter.self)(1)
}
