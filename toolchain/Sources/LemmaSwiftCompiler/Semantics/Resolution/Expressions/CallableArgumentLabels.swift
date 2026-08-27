// Swift body calls retain their written labels, while the LemmaScript-compatible specification
// dialect is positional. Keeping that policy in one value avoids duplicating it across ordinary
// calls, enum construction, raw-enum initialization, and structural construction.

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
