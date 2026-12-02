import CommonCrypto
import Foundation

@objc enum StatusCode: UInt, CustomStringConvertible {
  case unknown = 0
  case active = 1
  case closed = 2

  var description: String {
    switch self {
    case .unknown: return "unknown"
    case .active: return "active"
    case .closed: return "closed"
    }
  }
}

struct Tag: Equatable, CustomDebugStringConvertible {
  let id: Int
  var debugDescription: String { "Tag" }
}

enum CryptoConstants {
  //@ extern
  //@ pure
  //@ ensures \result == 16
  static let aesBlockSize = UInt64(kCCBlockSizeAES128)
}

//@ verify
//@ ensures \result == (a == b)
func sameTag(_ a: Tag, _ b: Tag) -> Bool {
  return a == b
}

//@ verify
//@ ensures \result == (a == .active)
func isStatusActive(_ a: StatusCode) -> Bool {
  return a == .active
}

//@ verify
//@ requires padded <= 1_000_000_000
//@ ensures \result == padded + 16 - (padded % 16)
//@ ensures \result % 16 == 0
func padToBlock(_ padded: UInt64) -> UInt64 {
  let block = CryptoConstants.aesBlockSize
  return padded + block - (padded % block)
}

//@ verify
//@ requires ms <= 1_000_000
//@ ensures \result == ms * 1_000_000
func millisToNanos(_ ms: UInt64) -> UInt64 {
  return ms * NSEC_PER_MSEC
}
