import Foundation

// The flags every subcommand shares, read straight from argv — this target has no
// argument-parsing dependency and must not gain one. Also holds the error type that
// every rejected invocation is reported as, since argument validity is what raises it.

/// Parsed command line, minus the subcommand name. Anything that is not a flag is
/// collected as a path, so `--` handling and ordering never matter to the caller.
struct Options {
  var configurationPath: String?
  var moduleName: String?
  var pretty = true
  /// `check` only: write the Dafny and stop, without invoking the prover.
  var emitOnly = false
  /// How long the prover may run before the result is discarded. A partial transcript must never
  /// be mistaken for a completed verification, so a timeout is a failure rather than a verdict.
  var timeout: TimeInterval?
  /// Extra arguments passed through to Dafny, in the order written.
  var dafnyArguments: [String] = []
  var paths: [String] = []

  static func parse(_ arguments: [String]) throws -> Options {
    var options = Options()
    var index = 0

    while index < arguments.count {
      let argument = arguments[index]
      switch argument {
      case "--config":
        index += 1
        guard index < arguments.count else {
          throw CommandError("--config requires a path.")
        }
        options.configurationPath = arguments[index]
      case "--module":
        index += 1
        guard index < arguments.count else {
          throw CommandError("--module requires a name.")
        }
        options.moduleName = arguments[index]
      case "--compact":
        options.pretty = false
      case "--emit-only":
        options.emitOnly = true
      case "--timeout":
        index += 1
        guard index < arguments.count, let seconds = TimeInterval(arguments[index]), seconds > 0
        else {
          throw CommandError("--timeout requires a positive number of seconds.")
        }
        options.timeout = seconds
      case "--dafny-arg":
        index += 1
        guard index < arguments.count else {
          throw CommandError("--dafny-arg requires a value.")
        }
        options.dafnyArguments.append(arguments[index])
      default:
        if argument.hasPrefix("-") {
          throw CommandError("Unknown option '\(argument)'.")
        }
        options.paths.append(argument)
      }
      index += 1
    }

    return options
  }
}

/// A usage mistake. `main()` renders it as `error: <message>` on stderr, which is why
/// `description` is the bare message and carries no prefix of its own.
struct CommandError: Error, CustomStringConvertible {
  let message: String

  init(_ message: String) {
    self.message = message
  }

  var description: String { message }
}
