// The exact ISSUE1 body with its true postcondition.
//@ verify
//@ ensures \result == 99
func measured() -> Int {
  let x = 0
  let x_2 = 99
  if true {
    let x = 1
    return x_2
  }
  return x
}

// Parameters and pre-existing suffixes share the same allocation scope.
//@ verify
//@ ensures \result == x_2
func parameters(_ x: Int, _ x_2: Int, _ x_3: Int) -> Int {
  if true {
    let x = x_3
    //@ assert x == x_3
    return x_2
  }
  return x_2
}

// Escaping must precede collision detection, including nested shadowing.
//@ verify
//@ ensures \result == swift_method
func escaped(_ method: Int, _ swift_method: Int, _ swift_method_2: Int) -> Int {
  if true {
    let method = swift_method_2
    //@ assert method == swift_method_2
    return swift_method
  }
  return swift_method
}

// Non-ASCII fallback names must not contain temporary compiler paths.
//@ verify
//@ ensures \result == 99
func unicodeNames() -> Int {
  let v = 0
  let café = 99
  let κόσμος = 2
  if true {
    let v = κόσμος
    //@ assert v == 2
    return café
  }
  return v
}

// Generated result, temporary, quantifier and validity binders must avoid locals.
//@ verify
//@ requires q0 == 7
//@ ensures \result == res_
//@ ensures exists(i: int, i == 0 && q0 == 7)
//@ ensures forall(i: nat, exists(j: nat, j == i))
func generatedNames(_ res: Int, _ res_: Int, _ tmp0: Int,
  _ tmp1: Int, _ q0: Int, _ i0: [[Int]], _ i1: Int) -> Int {
  let tmp2 = tmp0
  //@ assert tmp2 == tmp0
  return 0 + res_
}

// Loop specifications and body assertions keep the same outer binding.
//@ verify
//@ requires limit >= 0 && limit <= 10
//@ ensures \result == 99
func loopNames(_ limit: Int) -> Int {
  var x = 0
  let x_2 = 99
  //@ invariant x >= 0 && x <= limit
  //@ invariant x_2 == 99
  //@ decreases limit - x
  while x < limit {
    if true {
      let x = 1
      //@ assert x == 1 && x_2 == 99
      let unused = x
    }
    x = x + 1
  }
  return x_2
}

// Global overload names cannot collide with authored suffixes or local names.
//@ verify
//@ pure
//@ ensures \result == value
func choose(_ value: Int) -> Int { value }

//@ verify
//@ pure
//@ ensures \result == (value ? 2 : 3)
func choose(_ value: Bool) -> Int { value ? 2 : 3 }

//@ verify
//@ ensures \result == 4
func choose_2() -> Int { 4 }

// These also compete with generated companion declarations.
//@ verify
//@ ensures \result == 5
func choose_ensures() -> Int { 5 }

//@ verify
//@ ensures \result == 6
func choose_pure() -> Int { 6 }

//@ verify
//@ ensures \result == 2
func callOverload() -> Int {
  let choose_2 = 99
  //@ assert choose_2 == 99
  return choose(true)
}

//@ verify
//@ ensures \result == 4
func callSuffixed() -> Int { choose_2() }

// A type parameter must not capture a globally visible source function name.
//@ verify
//@ pure
//@ ensures \result.count == values.count
func genericNames<choose>(_ values: [choose]) -> [choose] { values }
