import Foundation
import CSourceKit
#if os(macOS)
import Darwin
#else
import Glibc
#endif

enum SwiftCompiler {
  static func arguments(sourcePath: String, moduleName: String) throws -> [String] {
    guard MemoryLayout<Int>.size == 8 else {
      throw SwiftCompilerError("The verification model requires a 64-bit Swift Int target")
    }
    var arguments = ["-module-name", moduleName, "-parse-as-library", sourcePath]
    #if os(macOS)
    let sdk = try output("/usr/bin/xcrun", ["--sdk", "macosx", "--show-sdk-path"])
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
    process.executableURL = try executable()
    process.arguments = ["-typecheck"] + arguments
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

  // Select swiftc beside the loaded SourceKit library, so a PATH change after
  // building cannot pair one compiler's typecheck with another's binding facts.
  private static func executable() throws -> URL {
    var info = Dl_info()
    let address = unsafeBitCast(sourcekitd_initialize as @convention(c) () -> Void,
      to: UnsafeRawPointer.self)
    guard dladdr(address, &info) != 0, let filename = info.dli_fname else {
      throw SwiftCompilerError("could not locate the loaded SourceKit toolchain")
    }
    var library = URL(fileURLWithPath: String(cString: filename)).deletingLastPathComponent()
    #if os(macOS)
    while library.lastPathComponent != "lib", library.path != "/" {
      library.deleteLastPathComponent()
    }
    #endif
    let compiler = library.deletingLastPathComponent().appendingPathComponent("bin/swiftc")
    guard FileManager.default.isExecutableFile(atPath: compiler.path) else {
      throw SwiftCompilerError("Swift compiler missing beside SourceKit: \(compiler.path)")
    }
    return compiler
  }

  private static func output(_ executable: String, _ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw SwiftCompilerError("toolchain discovery failed: \(executable)")
    }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

struct SwiftCompilerError: Error, CustomStringConvertible {
  let description: String

  init(_ description: String) {
    self.description = description
  }
}
