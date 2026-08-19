// The run stage: invokes the external Dafny CLI on a generated dfyconfig and reports what
// it said. Holds the three subcommands the toolchain knows and the settings they run under;
// spawning is delegated to DafnyProcessLaunching so tests never need Dafny installed.

import Foundation

/// Drives the Dafny CLI. Arguments are always built as an argv array, never a shell string,
/// so a path from a workspace configuration cannot become a command.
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

  /// Runs one operation against an existing configuration file.
  ///
  /// A timeout is reported as a thrown `.timedOut` rather than a result, because a partial
  /// transcript must never be mistaken for a completed verification.
  public func run(_ operation: DafnyOperation, configurationURL: URL) throws -> DafnyProcessResult {
    let configURL = configurationURL.standardizedFileURL
    guard FileManager.default.fileExists(atPath: configURL.path) else {
      throw DafnyRunnerError.invalidConfiguration(configURL)
    }
    let arguments = operation.arguments(configurationURL: configURL)
      + configuration.extraArguments
    let execution = try launch(arguments: arguments)
    try throwIfTimedOut(operation, execution: execution)
    return DafnyProcessResult(
      operation: operation,
      arguments: arguments,
      exitCode: execution.exitCode,
      stdout: execution.stdout,
      stderr: execution.stderr,
      duration: execution.duration,
      timedOut: execution.timedOut
    )
  }

  // MARK: - Verbs

  // Each verb names one operation so call sites read as intent rather than as an enum case.
  // The `run*(at:)` spellings are the original public API and are kept for source stability.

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

  // MARK: - Launching

  /// Every run goes through the injected launcher with the configured executable, timeout and
  /// environment, so a test double sees exactly what a real run would have been given.
  private func launch(arguments: [String]) throws -> DafnyProcessExecution {
    try launcher.run(
      executableURL: configuration.executableURL,
      arguments: arguments,
      timeout: configuration.timeout,
      environment: configuration.environment
    )
  }

  /// The partial transcript rides along on the error so a caller can still show what the prover
  /// managed to say before it was cut off.
  private func throwIfTimedOut(
    _ operation: DafnyOperation,
    execution: DafnyProcessExecution
  ) throws {
    guard execution.timedOut else { return }
    throw DafnyRunnerError.timedOut(
      operation: operation,
      timeout: configuration.timeout,
      stdout: execution.stdout,
      stderr: execution.stderr
    )
  }
}

/// Original name of `DafnyRunner`, kept so existing imports keep compiling.
public typealias DafnyToolRunner = DafnyRunner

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

/// Where the Dafny executable lives and how long it is allowed to take.
///
/// The timeout is floored above zero: a zero timeout would report every run as timed out
/// before the process had any chance to start.
public struct DafnyRunnerConfiguration: Equatable, Sendable {
  /// The Dafny release this runner's arguments are written against. Recorded for reporting
  /// only — nothing here interrogates the installed executable for its version.
  public static let supportedVersion = "4.11.0"

  public let executableURL: URL
  public let timeout: TimeInterval
  public let environment: [String: String]
  /// Extra arguments appended after the ones the operation builds, so a caller can pass a Dafny
  /// flag through without this type having to know what flags exist.
  public let extraArguments: [String]

  public init(
    executableURL: URL = DafnyRunnerConfiguration.locateDafny(),
    timeout: TimeInterval = 120,
    environment: [String: String] = [:],
    extraArguments: [String] = []
  ) {
    self.executableURL = executableURL
    self.timeout = max(0.001, timeout)
    self.environment = environment
    self.extraArguments = extraArguments
  }

  /// Where Dafny is, in the order a developer would expect it to be found: an explicit
  /// `LEMMASWIFT_DAFNY` override, then `PATH`, then the two Homebrew prefixes. Hardcoding a
  /// single path made the runner work only on Intel Homebrew installs.
  public static func locateDafny() -> URL {
    let fileManager = FileManager.default
    if let override = ProcessInfo.processInfo.environment["LEMMASWIFT_DAFNY"], !override.isEmpty {
      return URL(fileURLWithPath: override)
    }

    let searchPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
    let candidates =
      searchPath.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
      + [URL(fileURLWithPath: "/opt/homebrew/bin"), URL(fileURLWithPath: "/usr/local/bin")]

    for directory in candidates {
      let candidate = directory.appendingPathComponent("dafny")
      if fileManager.isExecutableFile(atPath: candidate.path) { return candidate }
    }
    return URL(fileURLWithPath: "/usr/local/bin/dafny")
  }
}
