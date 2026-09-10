// Backticks do not change a generic parameter's compiler identity or meaning.

//@ verify
func escapedInt<`Int`>(_ value: Int) -> `Int` { value }

//@ verify
func escapedBool<`Bool`>(_ value: `Bool`) -> Bool { value }

//@ verify
func escapedArray<`Array`>(_ value: Array) -> [`Array`] { [value] }

//@ verify
//@ ensures \result == value
func escapedBuiltin<`Int`>(_ value: `Swift`.`Int`, other: Int) -> Swift.`Int` {
  let copied: `Swift`.Int = value
  return copied
}

// Forwarding enforces polymorphism: an accidental Int/Bool encoding must fail.
//@ verify
func forwardEscapedInt<T>(_ value: T) -> T { escapedInt(value) }

//@ verify
func forwardEscapedBool<T>(_ value: T) -> T { escapedBool(value) }

//@ verify
func forwardEscapedArray<T>(_ value: T) -> [T] { escapedArray(value) }
