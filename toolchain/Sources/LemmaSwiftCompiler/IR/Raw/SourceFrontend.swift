public protocol SourceFrontend: Sendable {
  func parse(source: String, sourcePath: String, moduleName: String?) -> RawSourceFile
}
