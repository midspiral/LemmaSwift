import Foundation
import SourceKittenFramework

enum SwiftCompiler {
  static func arguments(sourcePath: String, moduleName: String) throws -> [String] {
    var arguments = ["-module-name", moduleName, "-parse-as-library", sourcePath]
    #if os(macOS)
    let sdk = sdkPath().trimmingCharacters(in: .whitespacesAndNewlines)
    guard !sdk.isEmpty, FileManager.default.fileExists(atPath: sdk) else {
      throw SwiftCompilerError("could not locate the macOS SDK")
    }
    arguments += ["-sdk", sdk]
    #endif
    return arguments
  }

  // SourceKit's indexing and type requests may succeed with partial results for
  // invalid Swift. Require the compiler to accept the input before exposing facts.
  static func typecheck(arguments: [String]) throws {
    let process = Process()
    #if os(macOS)
    let environment = ProcessInfo.processInfo.environment
    if let toolchain = environment["XCODE_DEFAULT_TOOLCHAIN_OVERRIDE"]
      ?? environment["TOOLCHAIN_DIR"] {
      process.executableURL = URL(fileURLWithPath: toolchain)
        .appendingPathComponent("usr/bin/swiftc")
      process.arguments = ["-typecheck"] + arguments
    } else {
      process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
      process.arguments = ["swiftc", "-typecheck"] + arguments
    }
    #else
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["swiftc", "-typecheck"] + arguments
    #endif
    let diagnostics = Pipe()
    process.standardOutput = FileHandle.nullDevice
    process.standardError = diagnostics
    try process.run()
    let data = diagnostics.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationReason == .exit, process.terminationStatus == 0 else {
      let message = String(decoding: data, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      throw SwiftCompilerError(message.isEmpty ? "swiftc typecheck failed" : message)
    }
  }
}

struct SwiftCompilerError: Error, CustomStringConvertible {
  let description: String

  init(_ description: String) {
    self.description = description
  }
}
