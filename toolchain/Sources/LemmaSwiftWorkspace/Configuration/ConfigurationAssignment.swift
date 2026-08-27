// One `key = value` line after lexical splitting but before the owning table interprets its
// quoting and value rules.

struct ConfigurationAssignment {
  let key: String
  let rawValue: String
}
