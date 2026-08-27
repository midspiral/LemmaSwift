// Re-renders the current project configuration so freshness checks the generator's semantics,
// not only whether the bytes on disk still match the bytes recorded by an old manifest.

func expectedDfyConfigHash(
  module: ModuleConfiguration,
  projectInputs: [String],
  dafnyVersion: String
) throws -> String {
  ProofHashing.text(
    try DfyConfigGenerator.render(
      moduleName: module.name,
      includes: projectInputs,
      textProfile: module.textProfile,
      dafnyVersion: dafnyVersion
    )
  )
}
