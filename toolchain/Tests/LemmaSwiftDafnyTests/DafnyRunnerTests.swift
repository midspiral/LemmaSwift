import Foundation
import LemmaSwiftDafny
import Testing

private struct RecordingLauncher: DafnyProcessLaunching {
  func run(
    executableURL: URL, arguments: [String], timeout: TimeInterval, environment: [String: String]
  ) throws -> DafnyProcessExecution {
    DafnyProcessExecution(exitCode: 0, stdout: "ok", stderr: "", duration: 0.01)
  }
}

@Test
func runnerUsesSafeVerbArgumentsAndCapturesOutput() throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  let config = directory.appendingPathComponent("dfyconfig.toml")
  try Data("[options]\n".utf8).write(to: config)
  let runner = DafnyRunner(
    configuration: DafnyRunnerConfiguration(executableURL: URL(fileURLWithPath: "/usr/bin/true")),
    launcher: RecordingLauncher()
  )
  let result = try runner.verify(configurationURL: config)
  #expect(result.succeeded)
  #expect(result.arguments == ["verify", config.path])
  #expect(result.stdout == "ok")
}

@Test
func runnerArgumentVectorsAreClosedOverGeneratedProjectConfiguration() throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  let config = directory.appendingPathComponent("dfyconfig.toml")
  try Data("[options]\n".utf8).write(to: config)
  let runner = DafnyRunner(
    configuration: DafnyRunnerConfiguration(executableURL: URL(fileURLWithPath: "/usr/bin/true")),
    launcher: RecordingLauncher()
  )

  for (operation, prefix) in [
    (DafnyOperation.format, ["format", "--check"]),
    (.verify, ["verify"]),
    (.audit, ["audit"]),
  ] {
    let result = try runner.run(operation, configurationURL: config)
    #expect(result.arguments == prefix + [config.path])
  }
}
