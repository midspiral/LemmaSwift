// The seam between DafnyRunner and an actual operating-system process: the protocol tests
// substitute to run the whole pipeline without Dafny installed, and the value a launch returns.
// The single real implementation lives in FoundationDafnyProcessLauncher.swift.

import Foundation

/// A small process abstraction keeps process execution testable without
/// requiring Dafny to be installed on a developer machine or in CI.
public protocol DafnyProcessLaunching: Sendable {
  func run(executableURL: URL, arguments: [String], timeout: TimeInterval, environment: [String: String]) throws -> DafnyProcessExecution
}

/// Raw outcome of one launch, before `DafnyRunner` pairs it with the operation and argv.
/// `exitCode` is nil exactly when the run was cut short by the timeout.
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
