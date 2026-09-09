import Foundation
import SourceKittenFramework

/// SourceKitten talks to process-global sourcekitd state. All requests share one gate so test
/// concurrency cannot overlap compiler operations from otherwise independent provider values.
enum SourceKitRequestGate {
  private static let lock = NSLock()

  static func send(_ request: Request) throws -> [String: SourceKitRepresentable] {
    lock.lock()
    defer { lock.unlock() }
    return try request.send()
  }
}
