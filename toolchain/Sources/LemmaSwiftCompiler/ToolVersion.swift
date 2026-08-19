// The single source of truth for "which lemmaswift produced this". Both the Raw IR
// generator stamp and the proof manifest's tool stamp read it, so an artifact can never
// claim one version while its manifest claims another.

public enum LemmaSwiftVersion {
  /// Stamped into generated artifacts and compared when deciding whether they are stale.
  public static let current = "0.1.0-dev"
}
