import Foundation

let genericSequenceHelperSource = """
  //@ contract Replaces one element while preserving the sequence length.
  //@ pure
  //@ verify
  //@ requires 0 <= target && target < values.length
  //@ ensures \\result.length == values.length
  public func setAt<Element>(
    _ values: [Element], _ target: Int, _ replacement: Element
  ) -> [Element] {
    var result: [Element] = []
    var index = 0
    //@ invariant 0 <= index && index <= values.length
    //@ invariant result.length == index
    //@ decreases values.length - index
    while index < values.count {
      if index == target {
        result.append(replacement)
      } else {
        result.append(values[index])
      }
      index = index + 1
    }
    return result
  }

  //@ contract Removes one element while preserving the order of the rest.
  //@ pure
  //@ verify
  //@ requires 0 <= target && target < values.length
  //@ ensures \\result.length == values.length - 1
  public func removeAt<Element>(_ values: [Element], _ target: Int) -> [Element] {
    var result: [Element] = []
    var index = 0
    //@ invariant 0 <= index && index <= values.length
    //@ invariant index <= target ==> result.length == index
    //@ invariant index > target ==> result.length == index - 1
    //@ decreases values.length - index
    while index < values.count {
      if index != target {
        result.append(values[index])
      }
      index = index + 1
    }
    return result
  }

  """

func fillGenericSequenceHelperProofSlots(_ generated: String) -> String {
  generated
    .replacingOccurrences(
      of: """
            ensures (InInt64(|setAt(values, target, replacement)|))
          {
          }
        """,
      with: """
            ensures (InInt64(|setAt(values, target, replacement)|))
          {
            values[..target] + [replacement] + values[target + 1..]
          }
        """
    )
    .replacingOccurrences(
      of: """
              invariant (|result| == index)
              decreases (|values| - index)
        """,
      with: """
              invariant (|result| == index)
              invariant (index <= target ==> result == values[..index])
              invariant (index > target ==> result == values[..target] + [replacement] + values[target + 1..index])
              decreases (|values| - index)
        """
    )
    .replacingOccurrences(
      of: """
            ensures (InInt64(|removeAt(values, target)|))
          {
          }
        """,
      with: """
            ensures (InInt64(|removeAt(values, target)|))
          {
            values[..target] + values[target + 1..]
          }
        """
    )
    .replacingOccurrences(
      of: """
              invariant ((index > target) ==> (|result| == (index - 1)))
              decreases (|values| - index)
        """,
      with: """
              invariant ((index > target) ==> (|result| == (index - 1)))
              invariant (index <= target ==> result == values[..index])
              invariant (index > target ==> result == values[..target] + values[target + 1..index])
              decreases (|values| - index)
        """
    )
}
