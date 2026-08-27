// Parsing the proof-relevant text profile is kept separate from the line-oriented TOML reader.
// A new profile must become an explicit accepted identity here; unknown spellings fail closed.

import LemmaSwiftCompiler

func configuredTextProfile(_ spelling: String, moduleName: String) throws
  -> VerificationTextProfile
{
  guard let profile = VerificationTextProfile(rawValue: spelling) else {
    throw WorkspaceError.invalidConfiguration(
      "Module '\(moduleName)' has invalid textProfile '\(spelling)'; "
        + "expected '\(VerificationTextProfile.current.rawValue)'."
    )
  }
  return profile
}
