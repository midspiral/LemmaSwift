// Reads the hand-rolled TOML subset that `lemmaswift.toml` is allowed to use:
// one `version` key and a sequence of `[[modules]]` tables. Deliberately not a
// general TOML parser — an unrecognised key must be rejected, not ignored, so a
// typo fails at load time instead of silently dropping a module from the pipeline.

import Foundation
import LemmaSwiftCompiler

struct ConfigurationParser {
  private static let moduleKeys: Set<String> = [
    "name", "sourceRoot", "proofRoot", "integerModel", "textProfile", "sources",
  ]

  private let baseDirectory: URL
  private var modules: [ModuleConfiguration] = []
  private var currentModule: [String: String]?
  private var currentModuleKeys: Set<String> = []
  private var version: Int?
  private var sawVersion = false

  init(baseDirectory: URL) {
    self.baseDirectory = baseDirectory
  }

  mutating func parse(_ source: String) throws -> LemmaSwiftConfiguration {
    for (lineIndex, rawLine) in source.split(separator: "\n", omittingEmptySubsequences: false)
      .enumerated()
    {
      try consume(String(rawLine), lineNumber: lineIndex + 1)
    }
    try closeCurrentModule()
    try validate()
    // The version is pinned rather than echoed: only version 1 survives validation.
    return LemmaSwiftConfiguration(version: 1, modules: modules, baseDirectory: baseDirectory)
  }

  private mutating func consume(_ rawLine: String, lineNumber: Int) throws {
    let line = Self.stripComment(rawLine).trimmingCharacters(in: .whitespaces)
    guard !line.isEmpty else { return }

    if line == "[[modules]]" {
      try openModuleTable()
      return
    }

    let assignment = try Self.assignment(in: line, lineNumber: lineNumber)
    if currentModule != nil {
      try assignModuleValue(key: assignment.key, rawValue: assignment.rawValue)
    } else {
      try assignTopLevelValue(key: assignment.key, rawValue: assignment.rawValue)
    }
  }

  /// A `[[modules]]` header ends the table before it, so the module it opened is
  /// validated at the header rather than at the end of the file.
  private mutating func openModuleTable() throws {
    try closeCurrentModule()
    currentModule = [:]
    currentModuleKeys = []
  }

  /// The value is kept exactly as written: quoting rules differ between module
  /// values and the top-level version, so each assignee validates its own.
  private static func assignment(
    in line: String,
    lineNumber: Int
  ) throws -> ConfigurationAssignment {
    guard let equals = line.firstIndex(of: "=") else {
      throw WorkspaceError.invalidConfiguration("Invalid configuration line \(lineNumber).")
    }
    return ConfigurationAssignment(
      key: line[..<equals].trimmingCharacters(in: .whitespaces),
      rawValue: line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
    )
  }

  private mutating func assignModuleValue(key: String, rawValue: String) throws {
    guard Self.moduleKeys.contains(key) else {
      throw WorkspaceError.invalidConfiguration(
        "Unknown module configuration key '\(key)'."
      )
    }
    guard currentModuleKeys.insert(key).inserted else {
      throw WorkspaceError.invalidConfiguration(
        "Duplicate module configuration key '\(key)'."
      )
    }
    if key == "sources" {
      // The array is parsed when the module closes; here it is only recognised, so the
      // one-line requirement fails with its own message rather than the string one.
      guard rawValue.hasPrefix("["), rawValue.hasSuffix("]") else {
        throw WorkspaceError.invalidConfiguration(
          "Module value 'sources' must be a single-line array of quoted strings.")
      }
      currentModule?[key] = rawValue
      return
    }
    guard rawValue.hasPrefix("\""), rawValue.hasSuffix("\"") else {
      throw WorkspaceError.invalidConfiguration(
        "Module value '\(key)' must be a quoted string.")
    }
    currentModule?[key] = String(rawValue.dropFirst().dropLast())
  }

  // An unparseable version — `version = abc` — is reported as an unknown key,
  // because "is this the version line" includes "does its value parse". That
  // wording is part of the tool's observable behaviour; do not split the guard.
  private mutating func assignTopLevelValue(key: String, rawValue: String) throws {
    guard key == "version", let parsedVersion = Int(rawValue) else {
      throw WorkspaceError.invalidConfiguration("Unknown top-level configuration key '\(key)'.")
    }
    guard !sawVersion else {
      throw WorkspaceError.invalidConfiguration(
        "Duplicate top-level configuration key 'version'.")
    }
    sawVersion = true
    version = parsedVersion
  }

  private mutating func closeCurrentModule() throws {
    guard let values = currentModule else { return }
    guard let name = values["name"], !name.isEmpty else {
      throw WorkspaceError.invalidConfiguration("A module is missing 'name'.")
    }
    guard let sourceRoot = values["sourceRoot"], !sourceRoot.isEmpty else {
      throw WorkspaceError.invalidConfiguration("Module '\(name)' is missing 'sourceRoot'.")
    }
    guard let proofRoot = values["proofRoot"], !proofRoot.isEmpty else {
      throw WorkspaceError.invalidConfiguration("Module '\(name)' is missing 'proofRoot'.")
    }
    let integerModel: VerificationIntegerModel
    if let spelling = values["integerModel"] {
      guard let parsed = VerificationIntegerModel(rawValue: spelling) else {
        throw WorkspaceError.invalidConfiguration(
          "Module '\(name)' has invalid integerModel '\(spelling)'; "
            + "expected 'mathematical' or 'swiftChecked'."
        )
      }
      integerModel = parsed
    } else {
      integerModel = .mathematical
    }
    let textProfile: VerificationTextProfile
    if let spelling = values["textProfile"] {
      guard let parsed = VerificationTextProfile(rawValue: spelling) else {
        // Wider Unicode profiles are a designed destination, not a hidden default: asking for
        // one by name deserves the staging answer rather than a bare unknown-value error.
        let staging =
          ["unicode", "unicodeNFC", "grapheme"].contains(spelling)
          ? " Wider text profiles are staged in DESIGN_SWIFT_STRINGS.md and are not"
            + " implemented; today's profiles are \(Self.textProfileSpellings)."
          : ""
        throw WorkspaceError.invalidConfiguration(
          "Module '\(name)' has invalid textProfile '\(spelling)'; expected "
            + "\(Self.textProfileSpellings)." + staging
        )
      }
      textProfile = parsed
    } else {
      textProfile = .asciiNoCR
    }
    modules.append(
      ModuleConfiguration(
        name: name,
        sourceRoot: sourceRoot,
        proofRoot: proofRoot,
        integerModel: integerModel,
        textProfile: textProfile,
        sources: try selection(named: values["sources"], moduleName: name)
      )
    )
    currentModule = nil
  }

  /// Every implemented profile, quoted as the configuration spells it.
  private static var textProfileSpellings: String {
    VerificationTextProfile.allCases.map { "'\($0.rawValue)'" }.joined(separator: " or ")
  }

  /// The `sources` entries, validated as selection: each must be a relative path that stays
  /// inside `sourceRoot`, because the proof tree mirrors root-relative source paths and an
  /// entry escaping the root would have no proof location. An empty list is refused rather
  /// than read as "select nothing" — a module that proves nothing should say so by omission.
  private func selection(named rawValue: String?, moduleName: String) throws -> [String]? {
    guard let rawValue else { return nil }
    let entries = try Self.quotedStrings(in: rawValue, moduleName: moduleName)
    guard !entries.isEmpty else {
      throw WorkspaceError.invalidConfiguration(
        "Module '\(moduleName)' has an empty sources list; "
          + "omit 'sources' to select the whole sourceRoot."
      )
    }
    for entry in entries {
      // Split textually: URL(fileURLWithPath:) would resolve `..` against the working
      // directory and hide exactly the component this guard exists to see.
      let components = entry.split(separator: "/")
      guard !entry.isEmpty, !entry.hasPrefix("/"), !components.contains("..") else {
        throw WorkspaceError.invalidConfiguration(
          "Module '\(moduleName)' sources entry '\(entry)' must be a relative path "
            + "inside sourceRoot."
        )
      }
    }
    return entries
  }

  /// Reads `["a", "b"]`: quoted strings separated by commas, all on one line. Anything
  /// else between the brackets — bare words, nested arrays, a trailing comma's ghost —
  /// is a configuration error, not something to guess about.
  private static func quotedStrings(in rawValue: String, moduleName: String) throws -> [String] {
    let inner = String(rawValue.dropFirst().dropLast())
    var entries: [String] = []
    var current: String?
    var expectsSeparator = false
    for character in inner {
      switch (current, character) {
      case (nil, "\""):
        guard !expectsSeparator else { throw invalidSources(moduleName) }
        current = ""
      case (nil, ","):
        guard expectsSeparator else { throw invalidSources(moduleName) }
        expectsSeparator = false
      case (nil, let character) where character.isWhitespace:
        break
      case (nil, _):
        throw invalidSources(moduleName)
      case (let value?, "\""):
        entries.append(value)
        current = nil
        expectsSeparator = true
      case (let value?, _):
        current = value + String(character)
      }
    }
    guard current == nil else { throw invalidSources(moduleName) }
    return entries
  }

  private static func invalidSources(_ moduleName: String) -> WorkspaceError {
    .invalidConfiguration(
      "Module '\(moduleName)' value 'sources' must be a single-line array of quoted strings.")
  }

  /// The checks run in this order because the earlier ones produce the message a
  /// reader can act on: a missing version explains an empty module list.
  private func validate() throws {
    guard version == 1 else {
      throw WorkspaceError.invalidConfiguration("Only configuration version 1 is supported.")
    }
    guard !modules.isEmpty else {
      throw WorkspaceError.invalidConfiguration("At least one module must be configured.")
    }
    let names = modules.map(\.name)
    guard Set(names).count == names.count else {
      throw WorkspaceError.invalidConfiguration("Module names must be unique.")
    }
    let sourceRoots = modules.map { standardizedPath($0.sourceRoot) }
    guard Set(sourceRoots).count == sourceRoots.count else {
      throw WorkspaceError.invalidConfiguration("Module source roots must be unique.")
    }
    let proofRoots = modules.map { standardizedPath($0.proofRoot) }
    guard Set(proofRoots).count == proofRoots.count else {
      throw WorkspaceError.invalidConfiguration("Module proof roots must be unique.")
    }
  }

  /// Uniqueness is judged on resolved paths, so `Sources/Core` and `./Sources/Core`
  /// collide the way they would on disk.
  private func standardizedPath(_ configuredPath: String) -> String {
    let url =
      configuredPath.hasPrefix("/")
      ? URL(fileURLWithPath: configuredPath)
      : baseDirectory.appendingPathComponent(configuredPath)
    return url.standardizedFileURL.path
  }

  /// `#` starts a comment unless it sits inside a quoted string.
  private static func stripComment(_ line: String) -> String {
    var inString = false
    var escaped = false
    for index in line.indices {
      let character = line[index]
      if escaped {
        escaped = false
      } else if character == "\\", inString {
        escaped = true
      } else if character == "\"" {
        inString.toggle()
      } else if character == "#", !inString {
        return String(line[..<index])
      }
    }
    return line
  }
}
