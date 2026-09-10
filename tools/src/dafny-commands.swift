import Foundation

func verifyDafny(_ source: String) throws -> String {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("lemmaswift-dafny-" + UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let input = directory.appendingPathComponent("verification.dfy")
  try source.write(to: input, atomically: true, encoding: .utf8)
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = ["dafny", "verify", "--verification-time-limit", "30", input.path]
  process.currentDirectoryURL = directory
  let output = Pipe()
  process.standardOutput = output
  process.standardError = output
  try process.run()
  let data = output.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  let message = String(decoding: data, as: UTF8.self)
    .trimmingCharacters(in: .whitespacesAndNewlines)
  guard process.terminationReason == .exit, process.terminationStatus == 0 else {
    throw TranslationError(message.isEmpty ? "Dafny verification failed" : message)
  }
  return message
}
