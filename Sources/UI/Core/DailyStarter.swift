import Foundation

/// The first screen's "Today" starter: one short prompt a day, picked by the day of the year from a fixed list, so it
/// is the same all day and changes at midnight. Half are Canvas builds (a live page), half technical questions (text), for advanced users.
public struct DailyStarter: Equatable, Sendable {
    public let prompt: String
    /// True for a Canvas toy: the starter turns Canvas on. False: a text question, Canvas off.
    public let canvas: Bool

    public init(prompt: String, canvas: Bool) {
        self.prompt = prompt
        self.canvas = canvas
    }

    public static let all: [DailyStarter] = [
        .init(prompt: "A double pendulum that shows chaos, with a fading trail.", canvas: true),
        .init(prompt: "Explain how a KV cache works and why it limits context length.", canvas: false),
        .init(prompt: "Conway's Game of Life I can draw on, with play, pause and step.", canvas: true),
        .init(prompt: "Write a Python script that finds duplicate files by SHA-256, with tests.", canvas: false),
        .init(prompt: "A Mandelbrot set I can zoom into by tapping.", canvas: true),
        .init(prompt: "Compare B-trees and LSM-trees: when would you pick each?", canvas: false),
        .init(prompt: "Bubble, merge and quick sort racing side by side on the same data.", canvas: true),
        .init(prompt: "Explain mixture-of-experts and why a 35B model can run on a phone.", canvas: false),
        .init(prompt: "A* pathfinding: I draw walls, it finds and animates the route.", canvas: true),
        .init(prompt: "Design a SQL schema for a library with loans and holds, with indexes.", canvas: false),
        .init(prompt: "A physics sandbox: tap to drop boxes and balls that collide and stack.", canvas: true),
        .init(prompt: "TCP versus QUIC: the real trade-offs, with numbers where you can.", canvas: false),
        .init(prompt: "A Web Audio synth with oscillator, filter and ADSR sliders.", canvas: true),
        .init(prompt: "Write an async Python scraper with rate limiting and retries.", canvas: false),
        .init(prompt: "The solar system with true orbital periods and a speed slider.", canvas: true),
        .init(prompt: "Explain quantization (FP16, INT8, NVFP4) and what each costs in quality.", canvas: false),
        .init(prompt: "Fourier circles drawing a square wave, with a slider for the term count.", canvas: true),
        .init(prompt: "Show how a digital signature proves who sent a message, worked through.", canvas: false),
        .init(prompt: "Particles that flow like a fluid around my finger.", canvas: true),
        .init(prompt: "Find the bug: def avg(xs): return sum(xs) / len(xs)", canvas: false),
        .init(prompt: "A tiny neural net learning XOR, drawing its decision boundary live.", canvas: true),
        .init(prompt: "Write a regex for IPv4 addresses and test it on tricky cases.", canvas: false),
        .init(prompt: "Voronoi diagram: colour 4-pixel squares by nearest point; drag points by finger.", canvas: true),
        .init(prompt: "How does Signal's double ratchet protect old messages if a key leaks?", canvas: false),
        .init(prompt: "An L-system tree with sliders for angle, length and depth.", canvas: true),
        .init(prompt: "Explain the CAP theorem using a real outage as the example.", canvas: false),
        .init(prompt: "Snake that speeds up, with a high score kept between games.", canvas: true),
        .init(prompt: "Derive the variance of a sum of two correlated random variables.", canvas: false),
        .init(prompt: "A 3D wireframe cube and torus I can rotate by dragging.", canvas: true),
        .init(prompt: "Write a bash one-liner for the 10 largest files in a folder, then explain it.", canvas: false)
    ]

    /// The starter for `date`'s day of the year (1 to 366) in `calendar`, going round the list.
    public static func pick(for date: Date, calendar: Calendar = .current, from list: [DailyStarter] = all) -> DailyStarter {
        precondition(!list.isEmpty)
        let day = calendar.ordinality(of: .day, in: .year, for: date) ?? 1
        return list[(day - 1) % list.count]
    }
}
