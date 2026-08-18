import Foundation
import LemmaSwiftCompiler

public struct ModuleConfiguration: Equatable, Sendable {
  public let name: String
  public let sourceRoot: String
  public let proofRoot: String

  public init(name: String, sourceRoot: String, proofRoot: String) {
    self.name = name
    self.sourceRoot = sourceRoot
    self.proofRoot = proofRoot
  }
}

public struct LemmaSwiftConfiguration: Equatable, Sendable {
  public let version: Int
  public let modules: [ModuleConfiguration]
  public let baseDirectory: URL

  public init(version: Int, modules: [ModuleConfiguration], baseDirectory: URL) {
    self.version = version
    self.modules = modules
    self.baseDirectory = baseDirectory
  }

  public static func load(from fileURL: URL) throws -> LemmaSwiftConfiguration {
    let source = try String(contentsOf: fileURL, encoding: .utf8)
    return try parse(source, baseDirectory: fileURL.deletingLastPathComponent())
  }

  public static func parse(
    _ source: String,
    baseDirectory: URL
  ) throws -> LemmaSwiftConfiguration {
    var version: Int?
    var modules: [ModuleConfiguration] = []
    var current: [String: String]?
    var currentKeys: Set<String> = []
    var sawVersion = false
    let moduleKeys: Set<String> = ["name", "sourceRoot", "proofRoot"]

    func finishModule(_ values: [String: String]?) throws -> ModuleConfiguration? {
      guard let values else { return nil }
      guard let name = values["name"], !name.isEmpty else {
        throw WorkspaceError.invalidConfiguration("A module is missing 'name'.")
      }
      guard let sourceRoot = values["sourceRoot"], !sourceRoot.isEmpty else {
        throw WorkspaceError.invalidConfiguration("Module '\(name)' is missing 'sourceRoot'.")
      }
      guard let proofRoot = values["proofRoot"], !proofRoot.isEmpty else {
        throw WorkspaceError.invalidConfiguration("Module '\(name)' is missing 'proofRoot'.")
      }
      return ModuleConfiguration(name: name, sourceRoot: sourceRoot, proofRoot: proofRoot)
    }

    for (lineIndex, rawLine) in source.split(separator: "\n", omittingEmptySubsequences: false)
      .enumerated()
    {
      let line = stripComment(String(rawLine)).trimmingCharacters(in: .whitespaces)
      guard !line.isEmpty else { continue }

      if line == "[[modules]]" {
        if let module = try finishModule(current) { modules.append(module) }
        current = [:]
        currentKeys = []
        continue
      }

      guard let equals = line.firstIndex(of: "=") else {
        throw WorkspaceError.invalidConfiguration("Invalid configuration line \(lineIndex + 1).")
      }
      let key = line[..<equals].trimmingCharacters(in: .whitespaces)
      let rawValue = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)

      if current != nil {
        guard moduleKeys.contains(String(key)) else {
          throw WorkspaceError.invalidConfiguration(
            "Unknown module configuration key '\(key)'."
          )
        }
        guard currentKeys.insert(String(key)).inserted else {
          throw WorkspaceError.invalidConfiguration(
            "Duplicate module configuration key '\(key)'."
          )
        }
        guard rawValue.hasPrefix("\""), rawValue.hasSuffix("\"") else {
          throw WorkspaceError.invalidConfiguration(
            "Module value '\(key)' must be a quoted string.")
        }
        current?[key] = String(rawValue.dropFirst().dropLast())
      } else if key == "version", let parsedVersion = Int(rawValue) {
        guard !sawVersion else {
          throw WorkspaceError.invalidConfiguration(
            "Duplicate top-level configuration key 'version'.")
        }
        sawVersion = true
        version = parsedVersion
      } else {
        throw WorkspaceError.invalidConfiguration("Unknown top-level configuration key '\(key)'.")
      }
    }

    if let module = try finishModule(current) { modules.append(module) }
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
    let absoluteConfiguredPath: (String) -> String = { configuredPath in
      let url =
        configuredPath.hasPrefix("/")
        ? URL(fileURLWithPath: configuredPath)
        : baseDirectory.appendingPathComponent(configuredPath)
      return url.standardizedFileURL.path
    }
    let sourceRoots = modules.map { absoluteConfiguredPath($0.sourceRoot) }
    guard Set(sourceRoots).count == sourceRoots.count else {
      throw WorkspaceError.invalidConfiguration("Module source roots must be unique.")
    }
    let proofRoots = modules.map { absoluteConfiguredPath($0.proofRoot) }
    guard Set(proofRoots).count == proofRoots.count else {
      throw WorkspaceError.invalidConfiguration("Module proof roots must be unique.")
    }

    return LemmaSwiftConfiguration(version: 1, modules: modules, baseDirectory: baseDirectory)
  }

  public func module(containing sourceURL: URL) -> ModuleConfiguration? {
    modules
      .filter { module in
        let root = absoluteURL(for: module.sourceRoot).standardizedFileURL.path
        let source = sourceURL.standardizedFileURL.path
        return source == root || source.hasPrefix(root + "/")
      }
      .max {
        absoluteURL(for: $0.sourceRoot).standardizedFileURL.path.count
          < absoluteURL(for: $1.sourceRoot).standardizedFileURL.path.count
      }
  }

  public func absoluteURL(for configuredPath: String) -> URL {
    if configuredPath.hasPrefix("/") {
      return URL(fileURLWithPath: configuredPath)
    }
    return baseDirectory.appendingPathComponent(configuredPath)
  }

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

public enum WorkspaceError: Error, Equatable, CustomStringConvertible {
  case invalidConfiguration(String)
  case pathDoesNotExist(String)
  case unsupportedSourcePath(String)
  case noSwiftSources(String)
  case sourceOutsideModule(String)
  case unreadableSource(String)

  public var description: String {
    switch self {
    case .invalidConfiguration(let message): message
    case .pathDoesNotExist(let path): "Path does not exist: \(path)"
    case .unsupportedSourcePath(let path): "Expected a Swift source file, got: \(path)"
    case .noSwiftSources(let message): message
    case .sourceOutsideModule(let path): "Source is outside every configured module: \(path)"
    case .unreadableSource(let path): "Could not read Swift source: \(path)"
    }
  }
}
