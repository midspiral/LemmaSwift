//@ verify
//@ ensures \result == 0
func selected() -> Int { 0 }

// Even unselected source must be valid Swift before helper queries begin.
func unselected() -> Int { missingOriginalName }
