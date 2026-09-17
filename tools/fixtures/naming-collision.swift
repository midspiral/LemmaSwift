// ISSUE1 debugger fixture: Swift returns 99. Before the fresh-name fix, the
// translator emitted an inner x_2 and incorrectly verified the result as 1.
// The postcondition is intentionally false; this is not a positive proof test.
// Run the lemmaswift executable with: gen <path-to-this-file>
// Break in bindingNames (resolve.swift), then DafnyNameAllocator (dafny.swift).

//@ verify
//@ ensures \result == 1
func namingCollision() -> Int {
  let x = 0
  let x_2 = 99
  if true {
    let x = 1
    return x_2 // Swift selects the outer x_2, not the inner x.
  }
  return x
}
