struct SelectedProperty {
  var value: Int {
    get { 1 }
    //@ verify
    //@ ensures false
    set { _ = newValue }
  }
}
