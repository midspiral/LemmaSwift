// The schema version the lower stage emits, published so a backend can refuse IR it was
// not built for. Nothing inside the pipeline branches on it; it exists to be reported.

/// What the lower stage currently guarantees, for tools that report or pin it.
public enum LoweringSupport {
  public static let backendNeutralIRVersion = VerificationModule.schemaVersion
}
