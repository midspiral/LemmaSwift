// Small spelling policies shared across semantic resolution.

enum DottedName {
  static func root(of name: String) -> String? {
    name.split(separator: ".", maxSplits: 1).first.map(String.init)
  }
}

enum CallableArgumentLabels {
  static func matches(_ label: String?, expected: String?, inContract: Bool) -> Bool {
    label == expected || (inContract && label == nil)
  }

  static func mismatch(expected: String?, found: String?) -> String {
    switch (expected, found) {
    case (let expected?, let found?): "Argument label '\(found)' should be '\(expected)'."
    case (let expected?, nil): "Missing argument label '\(expected)'."
    case (nil, let found?): "Extraneous argument label '\(found)'."
    case (nil, nil): "Argument labels do not match."
    }
  }
}

enum ReservedNames {
  static let generatedPrefix = "lemma"

  static func isReserved(_ name: String) -> Bool {
    name.hasPrefix(generatedPrefix)
  }

  static func message(for name: String) -> String {
    "'\(name)' starts with '\(generatedPrefix)', which the verifier reserves for the names it "
      + "generates. Rename it."
  }
}
