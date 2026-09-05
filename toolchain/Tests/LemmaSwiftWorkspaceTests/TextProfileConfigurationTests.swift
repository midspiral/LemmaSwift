// The text profile as configuration. One profile exists — ASCII without CR — and these pin the
// seam a wider Unicode profile will plug into: the module key parses, the default is explicit,
// asking for an unimplemented profile names the staging answer instead of a bare unknown-value
// error, and the chosen profile travels into freshness so changing it invalidates proofs rather
// than silently re-meaning them.

import Foundation
import LemmaSwiftCompiler
import Testing

@testable import LemmaSwiftWorkspace

private func parseConfiguration(_ text: String) throws -> LemmaSwiftConfiguration {
  try LemmaSwiftConfiguration.parse(text, baseDirectory: URL(fileURLWithPath: "/tmp"))
}

private let moduleHeader = """
  version = 1

  [[modules]]
  name = "Core"
  sourceRoot = "Sources/Core"
  proofRoot = "Proofs/Core"
  """

@Test
func textProfileDefaultsToASCIIWithoutCR() throws {
  let configuration = try parseConfiguration(moduleHeader)
  #expect(configuration.modules.first?.textProfile == .asciiNoCR)
}

@Test
func textProfileParsesExplicitly() throws {
  let configuration = try parseConfiguration(
    moduleHeader + "\ntextProfile = \"asciiNoCR\"\n")
  #expect(configuration.modules.first?.textProfile == .asciiNoCR)
}

@Test
func unknownTextProfileIsRefusedNamingTheSupportedValue() {
  #expect(throws: WorkspaceError.self) {
    _ = try parseConfiguration(moduleHeader + "\ntextProfile = \"latin1\"\n")
  }
}

@Test
func requestingUnicodeGetsTheStagingAnswer() {
  // The knob exists so asking for Unicode is a configuration request with an honest answer,
  // never a silent reinterpretation.
  do {
    _ = try parseConfiguration(moduleHeader + "\ntextProfile = \"unicode\"\n")
    Issue.record("An unimplemented profile must be refused.")
  } catch let error as WorkspaceError {
    let message = "\(error)"
    #expect(message.contains("asciiNoCR"))
    #expect(message.contains("not"))
    #expect(message.contains("staged") || message.contains("implemented"))
  } catch {
    Issue.record("Unexpected error type: \(error)")
  }
}

@Test
func profileIdentityIsVersioned() {
  // Headers, manifests, and freshness hashes carry this identity; its suffix moves when the
  // profile's meaning does.
  #expect(VerificationTextProfile.asciiNoCR.profileIdentity == "ascii-no-cr-1")
}

@Test
func utf8BytesParsesExplicitly() throws {
  let configuration = try parseConfiguration(
    moduleHeader + "\ntextProfile = \"utf8Bytes\"\n")
  #expect(configuration.modules.first?.textProfile == .utf8Bytes)
  #expect(VerificationTextProfile.utf8Bytes.profileIdentity == "utf8-bytes-1")
}

@Test
func theRefusalNamesEveryImplementedProfile() {
  // "utf8" is no longer a staging answer: the rung exists, under its configured spelling.
  do {
    _ = try parseConfiguration(moduleHeader + "\ntextProfile = \"utf8\"\n")
    Issue.record("A misspelled profile must be refused.")
  } catch let error as WorkspaceError {
    let message = "\(error)"
    #expect(message.contains("'asciiNoCR'"))
    #expect(message.contains("'utf8Bytes'"))
    #expect(!message.contains("staged"))
  } catch {
    Issue.record("Unexpected error type: \(error)")
  }
}

@Test
func unicodeNFCParsesAndNamesTheTablesItTrusts() throws {
  let configuration = try parseConfiguration(
    moduleHeader + "\ntextProfile = \"unicodeNFC\"\n")
  #expect(configuration.modules.first?.textProfile == .unicodeNFC)
  // The identity carries the Unicode version and table fingerprint, so a table change flips
  // freshness stale rather than silently re-meaning `==`.
  #expect(VerificationTextProfile.unicodeNFC.profileIdentity.hasPrefix("unicode-nfc-1+ucd16.0.0-"))
}

@Test
func graphemeParsesAndNamesBothTablesItTrusts() throws {
  let configuration = try parseConfiguration(moduleHeader + "\ntextProfile = \"grapheme\"\n")
  #expect(configuration.modules.first?.textProfile == .grapheme)
  #expect(VerificationTextProfile.grapheme.profileIdentity.hasPrefix("grapheme-1+ucd16.0.0-"))
  #expect(VerificationTextProfile.grapheme.profileIdentity.contains("+seg16.0.0..17.0.0-"))
}
