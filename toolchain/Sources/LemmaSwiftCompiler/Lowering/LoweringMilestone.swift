// Version stamps for the lower stage: the milestone this lowerer implements and the
// backend-neutral IR schema it emits. Reported by tooling so a backend can refuse IR it
// was not built for; nothing inside the pipeline branches on them.

/// Identifies what the lower stage currently guarantees, for tools that report or pin it.
public enum LoweringSupport {
  public static let milestone = "M2"
  public static let backendNeutralIRVersion = VerificationModule.schemaVersion
}
