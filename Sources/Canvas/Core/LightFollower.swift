import Foundation
import simd

/// Follows the torch of the phone that films this one. All pictures are as short as the camera can take them, so how
/// bright a light is in them says how strong it is, and a torch is far stronger than the lamps of a room. The strongest
/// light is taken; when it is hidden the place is kept until one as strong is back, and only a stronger one replaces it
/// (someone tapped the button before the torch was on). Only when nothing at all is seen are longer pictures tried, and
/// then the shortest is looked at again every few seconds. One place per picture; nothing of the picture is kept.
public struct LightFollower: Sendable {
    public struct Step: Sendable, Equatable {
        /// The light's middle in pixels from the picture's top left; nil while it is not seen.
        public var spot: SIMD2<Float>?
        /// Another light than before (or the first): its place now is straight ahead.
        public var isNew = false
    }

    /// `strength`: 1 is as bright as a picture can show.
    struct Light { var middle: SIMD2<Float>, strength: Float, cells: Int }

    /// Seconds the next picture should be exposed.
    public private(set) var exposure: Double
    private let shortest: Double, longest: Double
    /// Pictures until a change of exposure shows.
    private static let delay = 6
    private static let seen: UInt8 = 110, cell = 16

    private var wait = LightFollower.delay, looked = 0
    private var last: SIMD2<Float>?, step = SIMD2<Float>.zero
    /// How strong the followed light was in the last picture and at its strongest, and the strongest lamp seen beside it.
    private var now: Float = 0, best: Float = 0, lamps: Float = 0
    private var gone = 0, rival = 0, back = 0, candidate = 0, place = SIMD2<Float>.zero
    /// The exposure at which the followed light was found.
    private var home: Double, sinceLook = 0, avoid: SIMD2<Float>?

    /// `longest` stays short: a lamp may be found with it, a dark room is never lit up.
    public init(shortest: Double, longest: Double = 1.0 / 2000) {
        self.shortest = min(max(shortest, 1.0 / 60_000), longest)
        self.longest = longest
        exposure = self.shortest
        home = self.shortest
    }

    /// Reset view: choose again, and when several are equally strong, another one than now.
    public mutating func chooseAgain() {
        let old = last
        self = LightFollower(shortest: shortest, longest: longest)
        avoid = old
    }

    public mutating func step(_ base: UnsafePointer<UInt8>, width: Int, height: Int, row: Int) -> Step {
        step(Self.lights(base, width: width, height: height, row: row), long: Float(max(width, height)))
    }

    mutating func step(_ lights: [Light], long: Float) -> Step {
        if wait > 0 { wait -= 1; if last == nil || exposure != home { return Step() } }
        guard last != nil else { return search(lights, long) }
        if home > shortest, let looked = lookShort(lights, long) { return looked }
        return follow(lights, long)
    }

    /// Nothing yet: the shortest picture first, then longer ones, and round again.
    private mutating func search(_ lights: [Light], _ long: Float) -> Step {
        if let l = steady(strongest(lights, long), long) { return take(l) }
        looked += 1
        if candidate == 0, looked >= (exposure == shortest ? 20 : 6) {
            looked = 0
            expose(exposure >= longest * 0.99 ? shortest : exposure * 2)
        }
        return Step()
    }

    /// The followed light was only seen in a longer picture: is a stronger one there by now?
    private mutating func lookShort(_ lights: [Light], _ long: Float) -> Step? {
        sinceLook += 1
        if exposure == home {
            guard sinceLook > 90 else { return nil }
            expose(shortest); looked = 0; candidate = 0
            return Step()
        }
        if let l = steady(strongest(lights, long), long) { home = shortest; return take(l) }
        looked += 1
        if candidate == 0, looked >= 4 { expose(home); sinceLook = 0; gone = max(gone, 1) }
        return Step()
    }

    private mutating func follow(_ lights: [Light], _ long: Float) -> Step {
        guard let last else { return Step() }
        // While it is hidden it goes on a little the way it went.
        let near = long * 0.04, reach = long * 0.14, next = last + step * (1 + min(Float(gone), 3) * 0.7)
        // Clearly stronger than the lamps beside it, a light is this one again: a torch is a little weaker from further off
        // or turned away.
        let enough = min(best * 0.85, max(best * 0.4, lamps * 1.25))
        let here = lights.filter {
            let d = simd_distance($0.middle, next)
            // Back where it must be by now: at once, whatever else is as strong.
            if gone > 0 { return d < near * (1.5 + min(Float(gone), 5) * 0.2) && $0.strength >= enough }
            // Further off it is only the same light when it is as strong as a moment ago, and not while a hand dims it.
            return d < near || d < reach && now > best * 0.5 && $0.strength > now * 0.8 && $0.strength < now * 1.25 + 0.02
        }.max { fit($0, next, reach) < fit($1, next, reach) }
        // One that is stronger than this one ever was is another light.
        if let here {
            for l in lights where simd_distance(l.middle, here.middle) > near && l.strength < here.strength * 0.8 { lamps = max(lamps, l.strength) }
        }
        // Further away only as far as somebody has got with it since.
        let far = long * (0.14 + 0.015 * Float(gone))
        let other = lights.filter { l in
            guard let here else { return l.strength >= enough && (simd_distance(l.middle, next) < far || l.strength > best * 1.2) }
            return simd_distance(l.middle, here.middle) > near && l.strength >= enough && l.strength > here.strength * 1.2
        }.max { ($0.strength, $0.cells) < ($1.strength, $1.cells) }
        if let other {
            rival = simd_distance(other.middle, place) < reach ? rival + 1 : 1
            place = other.middle
            if rival >= (here == nil ? 3 : 5) {
                if other.strength > best * 1.2 { return take(other) }
                move(other.middle, SIMD2.zero, other.strength)
                return Step(spot: other.middle)
            }
        } else { rival = 0 }
        guard let here else { gone += 1; return Step() }
        move(here.middle, (here.middle - last) * 0.7, here.strength)
        return Step(spot: here.middle)
    }

    private mutating func move(_ to: SIMD2<Float>, _ by: SIMD2<Float>, _ strength: Float) {
        last = to; step = by; now = strength; best = max(best, strength); gone = 0
    }

    private mutating func take(_ l: Light) -> Step {
        best = 0; lamps = 0; rival = 0; candidate = 0; looked = 0; avoid = nil; home = exposure
        // Found in a longer picture: the shortest is looked at right away, before anyone has walked to the side.
        sinceLook = home > shortest ? 90 : 0
        move(l.middle, .zero, l.strength)
        return Step(spot: l.middle, isNew: true)
    }

    /// The same light at about the same place in five pictures.
    private mutating func steady(_ l: Light?, _ long: Float) -> Light? {
        guard let l else { candidate = 0; return nil }
        candidate = candidate > 0 && simd_distance(l.middle, place) < long * 0.14 ? candidate + 1 : 1
        place = l.middle
        return candidate >= 5 ? l : nil
    }

    private func strongest(_ lights: [Light], _ long: Float) -> Light? {
        guard let top = lights.map(\.strength).max() else { return nil }
        let equal = lights.filter { $0.strength > top * 0.9 }
        let others = equal.filter { l in avoid.map { simd_distance(l.middle, $0) > long * 0.1 } ?? true }
        return (others.isEmpty ? equal : others).max { $0.cells < $1.cells }
    }

    private mutating func expose(_ seconds: Double) {
        let next = min(max(seconds, shortest), longest)
        guard next != exposure else { return }
        exposure = next
        wait = Self.delay
    }

    private func fit(_ l: Light, _ next: SIMD2<Float>, _ reach: Float) -> Float {
        min(l.strength / max(now, 0.01), 1) - 0.5 * simd_distance(l.middle, next) / reach
    }

    /// The bright spots of a picture; none when light is spread all over it.
    static func lights(_ base: UnsafePointer<UInt8>, width: Int, height: Int, row: Int) -> [Light] {
        let c = cell, cols = width / c, rows = height / c
        guard cols > 2, rows > 2 else { return [] }
        // The brightest pixel of each cell, from every second one.
        var top = [UInt8](repeating: 0, count: cols * rows)
        for y in 0..<rows * c / 2 {
            let line = base + y * 2 * row, r = y * 2 / c * cols
            for x in 0..<cols * c / 2 {
                let v = line[x * 2], k = r + x * 2 / c
                if v > top[k] { top[k] = v }
            }
        }
        let bright = top.reduce(0) { $0 + ($1 >= seen ? 1 : 0) }
        guard bright > 0, bright * 8 < cols * rows else { return [] }
        // Bright cells that touch belong together.
        var done = [Bool](repeating: false, count: top.count), lights: [Light] = []
        for start in top.indices where top[start] >= seen && !done[start] {
            var group = [start], i = 0
            done[start] = true
            while i < group.count {
                let x = group[i] % cols, y = group[i] / cols
                i += 1
                for ny in max(y - 1, 0)...min(y + 1, rows - 1) { for nx in max(x - 1, 0)...min(x + 1, cols - 1) {
                    let n = ny * cols + nx
                    if top[n] >= seen, !done[n] { done[n] = true; group.append(n) }
                } }
            }
            var sum = SIMD2<Float>.zero, weight: Float = 0, peak: UInt8 = 0
            for k in group {
                for y in stride(from: k / cols * c, to: (k / cols + 1) * c, by: 1) {
                    for x in stride(from: k % cols * c, to: (k % cols + 1) * c, by: 1) {
                        let v = base[y * row + x]
                        peak = max(peak, v)
                        if v >= seen { let w = Float(v); sum += SIMD2(Float(x) + 0.5, Float(y) + 0.5) * w; weight += w }
                    }
                }
            }
            guard weight > 0 else { continue }
            // A camera's grey values are about the 2.2th root of the light.
            lights.append(Light(middle: sum / weight, strength: peak >= 250 ? 1 : pow(Float(max(peak, 17) - 16) / 239, 2.2), cells: group.count))
        }
        return lights
    }
}
