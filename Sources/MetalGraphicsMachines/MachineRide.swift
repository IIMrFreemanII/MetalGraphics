import Foundation

/// What a rider keeps in mind from step to step. It is part of the machine's state, so that they do the same again.
enum Ride {
  static let phase = 0, since = 1, clutch = 2, throttle = 3, up = 4, down = 5, tries = 6, place = 7, size = 8
  /// Off; riding on; pulling the clutch; pressing the lever; letting it come back; letting the clutch out.
  static let off = 0.0, on = 1.0, pull = 2.0, press = 3.0, lift = 4.0, release = 5.0
}

extension MachineSolver {
  /// The number of the gear that is in, or 0.
  func gearIn() -> Int {
    for i in 0..<dogCount {
      let d = dogs[i]
      if position[d.spec.slide] * d.way - abs(d.spec.from) > d.spec.edge { return d.spec.number }
    }
    return 0
  }

  /// One step of the rider's work: what their hands and their foot do next, from the speeds and the place of the drum.
  /// They have only the throttle, the clutch and the lever for it, as anybody who takes over from them.
  func ride(_ h: Double) {
    guard let r = plan.rider else { return }
    let mind = state + oRide, u = state + oU
    guard controls[r.on] > 0.5 else {
      for c in [r.clutch, r.up, r.down] { acting[c] = controls[c] }
      if let t = r.throttle { acting[t] = controls[t] }
      mind[Ride.phase] = Ride.off
      return
    }
    if mind[Ride.phase] == Ride.off {
      for i in 0..<Ride.size { mind[i] = 0 }
      mind[Ride.clutch] = min(1, max(0, controls[r.clutch]))
      mind[Ride.phase] = Ride.on
    }
    let given = r.throttle.map { min(1, max(0, controls[$0])) } ?? 1
    let speed = abs(u[bodies[r.engine].freedom]), out = u[bodies[r.output].freedom]
    let drum = state[bodies[r.drum].freedom], lever = state[bodies[r.lever].freedom]
    let near = r.places.indices.min { abs(r.places[$0].angle - drum) < abs(r.places[$1].angle - drum) }!
    let wanted = Int(controls[r.gear].rounded()), goal = r.places.firstIndex { $0.gear == wanted } ?? near
    let gear = gearIn(), there = near == goal && gear == r.places[goal].gear
    mind[Ride.since] += h
    let since = mind[Ride.since]
    func enter(_ phase: Double) {
      mind[Ride.phase] = phase
      mind[Ride.since] = 0
    }
    var clutch = 0.0, throttle = given, quick = 1 / 0.06
    /// Sets the foot on the way to the next gear. Neutral lies half a stroke from its neighbours, and is passed over.
    func press() {
      let up = goal > near || (goal == near && r.places[goal].angle > drum)
      var next = near
      if goal != near { next += up ? 1 : -1 }
      if next != goal, r.places[next].gear == 0 { next += up ? 1 : -1 }
      mind[Ride.place] = Double(next)
      enter(Ride.press)
    }
    /// The speed at which the engine would turn with the clutch out.
    func geared(_ place: Int) -> Double { abs(out * r.places[place].ratio) }

    switch mind[Ride.phase] {
    case Ride.on, Ride.release:
      if !there, mind[Ride.phase] == Ride.on || since > 0.1 {
        mind[Ride.tries] = 0
        enter(Ride.pull)
        clutch = 1
        throttle = 0
        break
      }
      let bound = geared(near)
      if gear == 0 { clutch = 0 } else if bound < r.low * 0.9, given < 0.01 {
        // Coming to a stop, or standing in gear.
        clutch = 1
      } else if speed < r.low { clutch = 1 } else if bound < r.high, speed - bound > 0.05 * r.high {
        // Away from standing: the clutch slips as far as the engine keeps its speed.
        clutch = min(1, max(0, (r.high - speed) / (r.high - r.low)))
      }
      if mind[Ride.phase] == Ride.release {
        quick = 1 / 0.3
        throttle = given * (1 - 0.8 * mind[Ride.clutch])
        if mind[Ride.clutch] < 0.02 || since > 1.5 { enter(Ride.on) }
      } else if clutch < mind[Ride.clutch] { quick = 1 / 0.8 }
    case Ride.pull:
      clutch = 1
      throttle = 0
      if mind[Ride.clutch] > 0.9 { press() }
    default:
      clutch = 1
      let aim = min(r.places.count - 1, max(0, Int(mind[Ride.place])))
      if mind[Ride.phase] == Ride.press {
        let up = r.places[aim].angle > drum
        // A gentle foot finds neutral.
        let force = r.places[aim].gear == 0 ? 0.45 : 1
        mind[Ride.up] = up ? force : 0
        mind[Ride.down] = up ? 0 : force
        let home = near == aim && gear == r.places[aim].gear
        if home || since > 0.25 {
          mind[Ride.tries] = home ? 0 : mind[Ride.tries] + 1
          enter(Ride.lift)
        }
      } else {
        mind[Ride.up] = 0
        mind[Ride.down] = 0
        if since > 0.03, abs(lever) < 0.03 || since > 0.25 {
          if there { enter(Ride.release) } else { press() }
        }
        // Dogs that stand face to face pass each other once the shaft turns a little.
        if mind[Ride.tries] > 0, !there { clutch = 0.75 }
      }
      // A little throttle on the way down, so that the shafts meet at one speed.
      let meet = geared(min(r.places.count - 1, max(0, Int(mind[Ride.place]))))
      throttle = meet > speed + 20 ? min(0.5, (meet - speed) / 300) : 0
    }
    let change = clutch - mind[Ride.clutch]
    mind[Ride.clutch] += min(quick * h, max(-quick * h, change))
    mind[Ride.throttle] = throttle
    acting[r.clutch] = mind[Ride.clutch]
    if let t = r.throttle { acting[t] = throttle }
    acting[r.up] = mind[Ride.up]
    acting[r.down] = mind[Ride.down]
  }
}
