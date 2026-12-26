/// Lowers the bit rate while pictures reach the iPad late, and raises it back once they don't. Late is judged against
/// the best delay seen on this link, as USB and every Wi-Fi network have their own. A short hiccup, common on Wi-Fi,
/// changes nothing.
struct RateControl {
    let ceiling: Int  // what the menu says
    private(set) var rate: Int
    private var best = Double.infinity
    private var changed = -Double.infinity
    private var lateSince: Double?

    init(ceiling: Int) {
        self.ceiling = ceiling
        rate = ceiling
    }

    /// `delay`: seconds from the capture to the iPad's answer; `now`: any steady clock. The new rate when it changes.
    mutating func update(delay: Double, now: Double) -> Int? {
        best = min(best + 0.0005, delay)  // creeps up, so one lucky picture doesn't set the bar forever
        if delay > best + 0.08 { lateSince = lateSince ?? now } else { lateSince = nil }
        guard now - changed > 1 else { return nil }
        let new: Int
        if let lateSince, now - lateSince > 0.5 { new = max(min(2_000_000, ceiling), rate * 7 / 10) }
        else if delay < best + 0.04 { new = min(ceiling, rate * 11 / 10) }
        else { return nil }
        guard new != rate else { return nil }
        changed = now
        rate = new
        return new
    }
}
