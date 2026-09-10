//@ backend dafny
// Paired proof domain: integer-valued numbers in [-100, 100], and dense arrays.
// This does not claim JavaScript floating-point or array-hole equivalence.

export function magnitude(value: number): number {
  //@ verify
  //@ requires value >= -100
  //@ requires value <= 100
  //@ ensures \result >= 0
  //@ ensures \result === value || \result === -value
  if (value < 0) {
    return -value;
  } else {
    return value;
  }
}

export function head<T>(values: T[]): T {
  //@ verify
  //@ requires values.length > 0
  return values[0];
}

export function length<T>(values: T[]): number {
  //@ verify
  //@ ensures \result === values.length
  return values.length;
}

export function increment(value: number): number {
  //@ verify
  //@ requires value >= 0
  //@ requires value <= 100
  //@ ensures \result === value + 1
  return value + 1;
}
