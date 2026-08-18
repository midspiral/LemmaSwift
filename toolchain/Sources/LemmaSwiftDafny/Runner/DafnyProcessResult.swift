// What one Dafny invocation yields: the captured transcript when the tool ran to completion,
// and the ways running it can fail. Produced by DafnyRunner at the end of the pipeline and
// handed to whatever reports verification outcomes.

import Foundation

/// A completed Dafny invocation, including the argv it was given so a failing run can be
/// reproduced by hand from the report alone.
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

  /// A timed-out run is never a success even though `stdout` may hold a partial transcript,
  /// so the timeout is checked before the exit status.
  public var succeeded: Bool { !timedOut && exitCode == 0 }
}

/// Why a Dafny invocation produced no usable result. Every case names something about the
/// environment — a missing tool, a missing config, a run that never finished — so none of
/// them may be reported as a verification failure of the user's code.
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
