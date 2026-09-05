// The higher text APIs on the grapheme profile: interpolation renders an integer through a Dafny
// function proved to produce decimal ASCII, and slicing is by whole Characters — a family emoji
// or a flag is never cut in half.

//@ pure
//@ verify
//@ requires 0 <= width && width <= title.count
//@ ensures \result.count == width
public func abbreviated(_ title: String, _ width: Int) -> String {
  return String(title.prefix(width))
}

//@ pure
//@ verify
//@ requires count == 3
//@ ensures \result == "3 guests"
public func guestLine(_ count: Int) -> String {
  return "\(count) guests"
}
