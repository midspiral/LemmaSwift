import Foundation

/// The Dafny operations LemmaSwift invokes.  Arguments are built as an argv
/// array and are never passed through a shell.
public enum DafnyOperation: String, Codable, Equatable, Sendable {
  case format
  case verify
  case audit

  fileprivate func arguments(configurationURL: URL) -> [String] {
    switch self {
    case .format:
      return ["format", "--check", configurationURL.path]
    case .verify:
      return ["verify", configurationURL.path]
    case .audit:
      return ["audit", configurationURL.path]
    }
  }
}

public struct DafnyRunnerConfiguration: Equatable, Sendable {
  public static let supportedVersion = "4.11.0"

  public let executableURL: URL
  public let timeout: TimeInterval
  public let environment: [String: String]

  public init(
    executableURL: URL = URL(fileURLWithPath: "/usr/local/bin/dafny"),
    timeout: TimeInterval = 120,
    environment: [String: String] = [:]
  ) {
    self.executableURL = executableURL
    self.timeout = max(0.001, timeout)
    self.environment = environment
  }
}

public struct DafnyProcessResult: Equatable, Sendable {
  public let operation: DafnyOperation
  public let arguments: [String]
  public let exitCode: Int32?
  public let stdout: String
  public let stderr: String
  public let duration: TimeInterval
  public let timedOut: Bool

  public init(
    operation: DafnyOperation,
    arguments: [String],
    exitCode: Int32?,
    stdout: String,
    stderr: String,
    duration: TimeInterval,
    timedOut: Bool = false
  ) {
    self.operation = operation
    self.arguments = arguments
    self.exitCode = exitCode
    self.stdout = stdout
    self.stderr = stderr
    self.duration = duration
    self.timedOut = timedOut
  }

  public var succeeded: Bool { !timedOut && exitCode == 0 }
}

public enum DafnyRunnerError: Error, Equatable, CustomStringConvertible {
  case invalidExecutable(URL)
  case invalidConfiguration(URL)
  case launchFailed(String)
  case timedOut(operation: DafnyOperation, timeout: TimeInterval, stdout: String, stderr: String)
  case outputEncodingFailed

  public var description: String {
    switch self {
    case .invalidExecutable(let url):
      return "Dafny executable is not executable: \(url.path)"
    case .invalidConfiguration(let url):
      return "Dafny configuration does not exist: \(url.path)"
    case .launchFailed(let message):
      return "Could not launch Dafny: \(message)"
    case .timedOut(let operation, let timeout, _, _):
      return "Dafny \(operation.rawValue) timed out after \(timeout) seconds."
    case .outputEncodingFailed:
      return "Dafny produced output that was not valid UTF-8."
    }
  }
}

/// A small process abstraction keeps process execution testable without
/// requiring Dafny to be installed on a developer machine or in CI.
public protocol DafnyProcessLaunching: Sendable {
  func run(executableURL: URL, arguments: [String], timeout: TimeInterval, environment: [String: String]) throws -> DafnyProcessExecution
}

public struct DafnyProcessExecution: Equatable, Sendable {
  public let exitCode: Int32?
  public let stdout: String
  public let stderr: String
  public let duration: TimeInterval
  public let timedOut: Bool

  public init(exitCode: Int32?, stdout: String, stderr: String, duration: TimeInterval, timedOut: Bool = false) {
    self.exitCode = exitCode
    self.stdout = stdout
    self.stderr = stderr
    self.duration = duration
    self.timedOut = timedOut
  }
}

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

    let temporaryDirectory = manager.temporaryDirectory
      .appendingPathComponent("LemmaSwift-Dafny-\(UUID().uuidString)", isDirectory: true)
    try manager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: temporaryDirectory) }

    let stdoutURL = temporaryDirectory.appendingPathComponent("stdout")
    let stderrURL = temporaryDirectory.appendingPathComponent("stderr")
    guard manager.createFile(atPath: stdoutURL.path, contents: nil),
      manager.createFile(atPath: stderrURL.path, contents: nil)
    else { throw DafnyRunnerError.launchFailed("Could not create temporary output files.") }

    let process = Process()
    process.executableURL = executableURL
    process.arguments = arguments
    if !environment.isEmpty {
      var merged = ProcessInfo.processInfo.environment
      environment.forEach { merged[$0.key] = $0.value }
      process.environment = merged
    }

    do {
      let stdoutHandle = try FileHandle(forWritingTo: stdoutURL)
      let stderrHandle = try FileHandle(forWritingTo: stderrURL)
      process.standardOutput = stdoutHandle
      process.standardError = stderrHandle
      let startedAt = Date()
      try process.run()
      var didTimeOut = false
      while process.isRunning {
        if Date().timeIntervalSince(startedAt) >= timeout {
          didTimeOut = true
          process.terminate()
          // Give a well-behaved Dafny process a brief opportunity to flush
          // diagnostics, then stop waiting. Process.terminate is intentionally
          // used instead of invoking a shell kill command.
          let graceDeadline = Date().addingTimeInterval(0.25)
          while process.isRunning && Date() < graceDeadline {
            Thread.sleep(forTimeInterval: 0.01)
          }
          break
        }
        Thread.sleep(forTimeInterval: 0.01)
      }
      if !process.isRunning { process.waitUntilExit() }
      try? stdoutHandle.close()
      try? stderrHandle.close()
      let duration = Date().timeIntervalSince(startedAt)
      let stdout = try String(contentsOf: stdoutURL, encoding: .utf8)
      let stderr = try String(contentsOf: stderrURL, encoding: .utf8)
      return DafnyProcessExecution(
        exitCode: didTimeOut ? nil : process.terminationStatus,
        stdout: stdout,
        stderr: stderr,
        duration: duration,
        timedOut: didTimeOut
      )
    } catch let error as DafnyRunnerError {
      throw error
    } catch let error as CocoaError where error.code == .fileReadInapplicableStringEncoding {
      throw DafnyRunnerError.outputEncodingFailed
    } catch {
      throw DafnyRunnerError.launchFailed(error.localizedDescription)
    }
  }
}

public struct DafnyRunner: Sendable {
  public let configuration: DafnyRunnerConfiguration
  private let launcher: any DafnyProcessLaunching

  public init(
    configuration: DafnyRunnerConfiguration = DafnyRunnerConfiguration(),
    launcher: any DafnyProcessLaunching = FoundationDafnyProcessLauncher()
  ) {
    self.configuration = configuration
    self.launcher = launcher
  }

  public func run(_ operation: DafnyOperation, configurationURL: URL) throws -> DafnyProcessResult {
    let configURL = configurationURL.standardizedFileURL
    guard FileManager.default.fileExists(atPath: configURL.path) else {
      throw DafnyRunnerError.invalidConfiguration(configURL)
    }
    let arguments = operation.arguments(configurationURL: configURL)
    let execution = try launcher.run(
      executableURL: configuration.executableURL,
      arguments: arguments,
      timeout: configuration.timeout,
      environment: configuration.environment
    )
    let result = DafnyProcessResult(
      operation: operation,
      arguments: arguments,
      exitCode: execution.exitCode,
      stdout: execution.stdout,
      stderr: execution.stderr,
      duration: execution.duration,
      timedOut: execution.timedOut
    )
    if execution.timedOut {
      throw DafnyRunnerError.timedOut(
        operation: operation,
        timeout: configuration.timeout,
        stdout: execution.stdout,
        stderr: execution.stderr
      )
    }
    return result
  }

  public func format(configurationURL: URL) throws -> DafnyProcessResult {
    try run(.format, configurationURL: configurationURL)
  }

  public func runFormat(at url: URL) throws -> DafnyProcessResult {
    try format(configurationURL: url)
  }

  public func verify(configurationURL: URL) throws -> DafnyProcessResult {
    try run(.verify, configurationURL: configurationURL)
  }

  public func runVerify(at url: URL) throws -> DafnyProcessResult {
    try verify(configurationURL: url)
  }

  public func audit(configurationURL: URL) throws -> DafnyProcessResult {
    try run(.audit, configurationURL: configurationURL)
  }

  public func runAudit(at url: URL) throws -> DafnyProcessResult {
    try audit(configurationURL: url)
  }
}

public typealias DafnyToolRunner = DafnyRunner
