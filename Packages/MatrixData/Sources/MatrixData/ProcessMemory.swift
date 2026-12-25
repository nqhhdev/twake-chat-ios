import Foundation
import os

public enum ProcessMemory {
  static let avatarFloor = 8 * 1024 * 1024

  public static func available() -> Int { Int(os_proc_available_memory()) }

  static func isLow(available: Int) -> Bool { available > 0 && available < avatarFloor }

  public static func peakFootprint() -> Int64? {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    return result == KERN_SUCCESS ? info.ledger_phys_footprint_peak : nil
  }

  public static func logPeak() {
    #if DEBUG
      guard let peak = peakFootprint() else { return }
      Logger(subsystem: "org.linagora.twake.chat", category: "Memory")
        .debug("peak footprint \(peak, privacy: .public) bytes")
    #endif
  }
}
