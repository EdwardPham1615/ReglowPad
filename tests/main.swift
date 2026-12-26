// `make test`: the bit rate goes down while pictures are late, has a floor, and comes back.
func run(_ control: inout RateControl, delay: Double, from start: Double, seconds: Double) {
    for i in 0..<Int(seconds * 60) { _ = control.update(delay: delay, now: start + Double(i) / 60) }
}
var control = RateControl(ceiling: 16_000_000)
run(&control, delay: 0.030, from: 0, seconds: 5)
precondition(control.rate == 16_000_000)
run(&control, delay: 0.060, from: 5, seconds: 5)  // a little later than the best: hold
precondition(control.rate == 16_000_000)
run(&control, delay: 0.200, from: 10, seconds: 0.3)  // a hiccup
run(&control, delay: 0.030, from: 10.3, seconds: 0.2)
precondition(control.rate == 16_000_000)
run(&control, delay: 0.300, from: 10.5, seconds: 0.6)
precondition(control.rate == 11_200_000)  // late for half a second: one step, then at most one a second
run(&control, delay: 0.250, from: 11, seconds: 3)
precondition(control.rate < 6_000_000 && control.rate >= 2_000_000)
var stuck = RateControl(ceiling: 16_000_000)
_ = stuck.update(delay: 0.03, now: 0)
for i in 1...60 { _ = stuck.update(delay: Double(i), now: Double(i) * 2) }
precondition(stuck.rate == 2_000_000)
run(&control, delay: 0.030, from: 20, seconds: 40)
precondition(control.rate == 16_000_000)
var low = RateControl(ceiling: 1_000_000)  // never above what the menu says, whatever the floor
_ = low.update(delay: 0.03, now: 0)
_ = low.update(delay: 1, now: 5)
precondition(low.rate == 1_000_000)
print("bit rate: ok")
