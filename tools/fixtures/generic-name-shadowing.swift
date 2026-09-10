// Compiler facts must distinguish generic names from qualified Swift builtins.

//@ verify
func identity<Int>(_ value: Int) -> Int { value }

//@ verify
//@ ensures \result == value
func builtin<Int>(_ value: Swift.Int, other: Int) -> Swift.Int {
  let copied: Swift.Int = value
  return copied
}

//@ verify
func boolean<Bool>(_ value: Bool) -> Bool { value }

//@ verify
//@ ensures \result == value
func builtinBool<Bool>(_ value: Swift.Bool, other: Bool) -> Swift.Bool {
  let copied: Swift.Bool = value
  return copied
}

//@ verify
func sequence<Array>(_ value: Array) -> [Array] { [value] }

//@ verify
func typedSequence<Array>(_ value: Array) -> Swift.Array<Array> { [value] }

// These calls would fail Dafny typechecking if shadowed Int/Bool became builtins.
//@ verify
func forwardIntName<T>(_ value: T) -> T { identity(value) }

//@ verify
func forwardBoolName<T>(_ value: T) -> T { boolean(value) }

//@ verify
func forwardArrayName<T>(_ value: T) -> [T] { sequence(value) }
