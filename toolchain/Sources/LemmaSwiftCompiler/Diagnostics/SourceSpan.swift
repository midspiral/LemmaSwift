public struct SourcePosition: Codable, Equatable, Sendable {
  public let utf8Offset: Int
  public let line: Int
  public let column: Int

  public init(utf8Offset: Int, line: Int, column: Int) {
    self.utf8Offset = utf8Offset
    self.line = line
    self.column = column
  }
}

public struct SourceSpan: Codable, Equatable, Sendable {
  public let file: String
  public let start: SourcePosition
  public let end: SourcePosition

  public init(file: String, start: SourcePosition, end: SourcePosition) {
    self.file = file
    self.start = start
    self.end = end
  }
}

public struct RelativeSourceSpan: Codable, Equatable, Sendable {
  public let startUTF8Offset: Int
  public let endUTF8Offset: Int

  public init(startUTF8Offset: Int, endUTF8Offset: Int) {
    self.startUTF8Offset = startUTF8Offset
    self.endUTF8Offset = endUTF8Offset
  }
}
