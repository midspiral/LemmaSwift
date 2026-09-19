struct LapRecord { let duration: Int }

//@ verify
//@ ensures \result == 99
func wrongDuration() -> Int {
  let lap = LapRecord(duration: 1)
  return lap.duration
}
