// The one real implementation of the launch seam: spawns the Dafny CLI as an operating-system
// process and reports how it ended. Output goes to temporary files rather than pipes so a noisy
// prover cannot deadlock the toolchain by filling a pipe while we wait for the process to exit.

import Foundation

/// Default Foundation implementation.  It writes process output to temporary
/// files so a noisy prover cannot deadlock by filling a pipe while we wait.
public struct FoundationDafnyProcessLauncher: DafnyProcessLaunching {
  public init() {}

  public func run(
    executableURL: URL,
    arguments: [String],
    timeout: TimeInterval,
    environment: [String: String]
  ) throws -> DafnyProcessExecution {
    let manager = FileManager.default
    guard manager.isExecutableFile(atPath: executableURL.path) else {
      throw DafnyRunnerError.invalidExecutable(executableURL)
    }

    let directory = try makeTemporaryDirectory(manager: manager)
    defer { try? manager.removeItem(at: directory) }
    let outputFiles = try makeOutputFiles(in: directory, manager: manager)
    let process = makeProcess(
      executableURL: executableURL,
      arguments: arguments,
      environment: environment
    )

    do {
      return try execute(process, writingTo: outputFiles, timeout: timeout)
    } catch {
      throw runnerError(for: error)
    }
  }

  /// Each run gets its own directory, so two runs in the same process cannot read each other's
  /// transcript and the caller's `defer` can delete everything by deleting one path.
  private func makeTemporaryDirectory(manager: FileManager) throws -> URL {
    let directory = manager.temporaryDirectory
      .appendingPathComponent("LemmaSwift-Dafny-\(UUID().uuidString)", isDirectory: true)
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func makeOutputFiles(in directory: URL, manager: FileManager) throws -> DafnyOutputFiles {
    let stdoutURL = directory.appendingPathComponent("stdout")
    let stderrURL = directory.appendingPathComponent("stderr")
    guard manager.createFile(atPath: stdoutURL.path, contents: nil),
      manager.createFile(atPath: stderrURL.path, contents: nil)
    else { throw DafnyRunnerError.launchFailed("Could not create temporary output files.") }
    return DafnyOutputFiles(stdoutURL: stdoutURL, stderrURL: stderrURL)
  }

  /// An empty override leaves `process.environment` nil so the child inherits ours untouched;
  /// anything else is merged over a copy, never used as the child's whole environment.
  private func makeProcess(
    executableURL: URL,
    arguments: [String],
    environment: [String: String]
  ) -> Process {
    let process = Process()
    process.executableURL = executableURL
    process.arguments = arguments
    guard !environment.isEmpty else { return process }
    var merged = ProcessInfo.processInfo.environment
    environment.forEach { merged[$0.key] = $0.value }
    process.environment = merged
    return process
  }

  /// The order here is load-bearing: the write handles are closed only once the process has
  /// stopped, and the transcript is read only once the handles are closed, so nothing reads a
  /// file the child may still be writing to.
  private func execute(
    _ process: Process,
    writingTo outputFiles: DafnyOutputFiles,
    timeout: TimeInterval
  ) throws -> DafnyProcessExecution {
    let stdoutHandle = try FileHandle(forWritingTo: outputFiles.stdoutURL)
    let stderrHandle = try FileHandle(forWritingTo: outputFiles.stderrURL)
    process.standardOutput = stdoutHandle
    process.standardError = stderrHandle
    let startedAt = Date()
    try process.run()
    let timedOut = didTimeOut(waitingFor: process, startedAt: startedAt, timeout: timeout)
    if !process.isRunning { process.waitUntilExit() }
    try? stdoutHandle.close()
    try? stderrHandle.close()
    return try execution(of: process, from: outputFiles, startedAt: startedAt, timedOut: timedOut)
  }

  /// Polls instead of blocking in `waitUntilExit`, because a blocked wait could never notice the
  /// timeout. Returns whether the timeout fired.
  private func didTimeOut(
    waitingFor process: Process,
    startedAt: Date,
    timeout: TimeInterval
  ) -> Bool {
    while process.isRunning {
      guard Date().timeIntervalSince(startedAt) >= timeout else {
        Thread.sleep(forTimeInterval: 0.01)
        continue
      }
      process.terminate()
      waitForFlush(of: process)
      return true
    }
    return false
  }

  /// Give a well-behaved Dafny process a brief opportunity to flush
  /// diagnostics, then stop waiting. Process.terminate is intentionally
  /// used instead of invoking a shell kill command.
  private func waitForFlush(of process: Process) {
    let graceDeadline = Date().addingTimeInterval(0.25)
    while process.isRunning && Date() < graceDeadline {
      Thread.sleep(forTimeInterval: 0.01)
    }
  }

  /// A timed-out run reports no exit code at all rather than the status `terminate` produced,
  /// so a killed prover can never be mistaken for one that finished.
  private func execution(
    of process: Process,
    from outputFiles: DafnyOutputFiles,
    startedAt: Date,
    timedOut: Bool
  ) throws -> DafnyProcessExecution {
    let duration = Date().timeIntervalSince(startedAt)
    let stdout = try String(contentsOf: outputFiles.stdoutURL, encoding: .utf8)
    let stderr = try String(contentsOf: outputFiles.stderrURL, encoding: .utf8)
    return DafnyProcessExecution(
      exitCode: timedOut ? nil : process.terminationStatus,
      stdout: stdout,
      stderr: stderr,
      duration: duration,
      timedOut: timedOut
    )
  }

  /// Everything below the launch boundary is reported as a `DafnyRunnerError`, so a caller never
  /// has to interpret a raw Foundation error. Undecodable output is named separately: it means
  /// the prover ran and its transcript is unusable, not that the launch failed.
  private func runnerError(for error: any Error) -> DafnyRunnerError {
    if let runnerError = error as? DafnyRunnerError { return runnerError }
    if isUndecodableOutput(error) { return .outputEncodingFailed }
    return .launchFailed(error.localizedDescription)
  }

  /// Foundation reports a non-UTF-8 transcript as a `CocoaError`; only this one code means the
  /// prover's output is unreadable, so every other `CocoaError` is still a launch failure.
  private func isUndecodableOutput(_ error: any Error) -> Bool {
    guard let cocoaError = error as? CocoaError else { return false }
    return cocoaError.code == .fileReadInapplicableStringEncoding
  }
}

/// The two files one run's output is captured in. They live in a directory the launcher owns and
/// deletes, so these paths never outlive the run that created them.
private struct DafnyOutputFiles {
  let stdoutURL: URL
  let stderrURL: URL
}
