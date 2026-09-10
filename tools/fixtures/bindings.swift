// Binding facts come from SourceKit; π 🧭 also exercise UTF-8 byte offsets.

func choose(_ value: Int) -> Int {
  value + 1
}

func choose(_ value: String) -> String {
  value + "!"
}

func identity<T>(_ value: T) -> T {
  value
}

func exercise(_ seed: Int) -> String {
  let inferredNumber = identity(seed)
  let overloadedNumber = choose(inferredNumber)
  let token = identity("outer")
  let overloadedText = choose(token)

  do {
    let token = identity(seed)
    let shadowedNumber = choose(token)
    _ = shadowedNumber
  }

  _ = overloadedNumber
  return choose(overloadedText)
}
