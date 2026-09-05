import Foundation
import Testing

@testable import LemmaSwiftWorkspace

@Test
func atomicWriterReplacesAnExistingFile() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let destination = root.appendingPathComponent("artifact.dfy")

  try AtomicFileWriter.write(Data("first\n".utf8), to: destination)
  try AtomicFileWriter.write(Data("second\n".utf8), to: destination)

  #expect(try Data(contentsOf: destination) == Data("second\n".utf8))
}
