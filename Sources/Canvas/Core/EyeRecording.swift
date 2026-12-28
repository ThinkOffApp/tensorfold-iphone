import Foundation
import simd

/// The numbers of the last minute, to play a real movement again on a Mac: one line a camera picture, no pictures. Only
/// test versions write it (HologramView).
public struct EyeRecording: Sendable {
    public struct Line: Sendable, Equatable {
        /// Seconds since the phone started, when the picture was taken.
        public var time: Double
        public var kind: Sight.Kind
        public var side: Float
        /// What the picture said, in centimetres from the lens.
        public var point: SIMD3<Float>
        /// As the phone told it; nil when the view is flat.
        public var hinge: Float?
        /// Of the view, from the left and the top.
        public var lens: SIMD2<Float>
        /// Centimetres in the fold's own axes; for the flat view how far it leans, in hundredths of a radian.
        public var drawn: SIMD3<Float>

        public init(time: Double, kind: Sight.Kind, side: Float, point: SIMD3<Float>, hinge: Float?, lens: SIMD2<Float>, drawn: SIMD3<Float>) {
            self.time = time; self.kind = kind; self.side = side; self.point = point; self.hinge = hinge; self.lens = lens; self.drawn = drawn
        }
    }

    public static let header = "time,kind,side,x_cm,y_cm,z_cm,fold_deg,lens_x,lens_y,drawn_x,drawn_y,drawn_z"
    public static let seconds = 60.0
    public private(set) var lines: [Line] = []

    public init() {}

    public mutating func add(_ l: Line) {
        lines.append(l)
        // In lumps, so that the array is not moved with each picture.
        if let first = lines.first, l.time - first.time > Self.seconds + 5 { lines.removeAll { l.time - $0.time > Self.seconds } }
    }

    public var text: String {
        guard let end = lines.last?.time else { return Self.header + "\n" }
        return Self.header + "\n" + lines.filter { end - $0.time <= Self.seconds }.map { l in
            let n = [l.side, l.point.x, l.point.y, l.point.z].map { String(format: "%.3f", $0) }
            let m = [l.lens.x, l.lens.y, l.drawn.x, l.drawn.y, l.drawn.z].map { String(format: "%.3f", $0) }
            return ([String(format: "%.4f", l.time), l.kind.rawValue] + n + [l.hinge.map { String(format: "%.2f", $0) } ?? ""] + m).joined(separator: ",")
        }.joined(separator: "\n") + "\n"
    }

    public static func read(_ text: String) -> [Line] {
        text.split(separator: "\n").compactMap { row in
            let c = row.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard c.count == 12, let t = Double(c[0]), let kind = Sight.Kind(rawValue: c[1]) else { return nil }
            let f = c.map { Float($0) }
            guard let side = f[2], let x = f[3], let y = f[4], let z = f[5], let lx = f[7], let ly = f[8], let dx = f[9], let dy = f[10], let dz = f[11] else { return nil }
            return Line(time: t, kind: kind, side: side, point: SIMD3(x, y, z), hinge: f[6], lens: SIMD2(lx, ly), drawn: SIMD3(dx, dy, dz))
        }
    }
}
