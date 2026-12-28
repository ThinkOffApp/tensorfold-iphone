import Foundation

/// 3D Canvas content: a small scene of shapes that the model writes as JSON, read leniently from its reply. The app
/// draws it (Sources/Canvas/HologramView.swift) standing in the fold of a half-folded iPhone Duo, or as a turnable 3D
/// view when the phone is flat. Pure Swift, no UI.
///
/// Stage units: x -1...1 left to right, y 0...1 up from the floor, z -1...1 back (the hinge) to front. Sizes are in the
/// same units, per axis: a sphere of size [0.6, 0.4, 0.4] is an ellipsoid 0.6 wide.
public struct HologramScene: Equatable, Sendable {
    public var title: String?
    public var mood: Mood
    /// Turns per second of the whole scene about its middle.
    public var spin: Float
    public var objects: [HologramObject]

    public enum Mood: String, CaseIterable, Sendable { case dark, night, day, sunset, space }
}

public struct HologramObject: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable { case box, sphere, cylinder, cone, torus, pyramid, text, tree }

    public var kind: Kind
    public var position: SIMD3<Float>
    public var size: SIMD3<Float>
    public var color: HologramColor
    /// Degrees about x, y and z, applied in that order.
    public var rotation: SIMD3<Float> = .zero
    /// Turns per second about the object's own up axis.
    public var spin: Float = 0
    /// Turns per second about the scene's upright middle line (a planet round its sun).
    public var orbit: Float = 0
    /// Height of a slow up-and-down float, in stage units.
    public var bob: Float = 0
    /// Lit from within: not shaded (a sun, eyes, a lamp's bulb).
    public var glow = false
    public var text = ""
    /// Torus only: the tube's thickness as a share of the ring's width, and how much of the ring there is, in degrees.
    public var tube: Float = 0.2
    public var arc: Float = 360
}

public struct HologramColor: Equatable, Sendable {
    public var r: Float, g: Float, b: Float
    public init(_ r: Float, _ g: Float, _ b: Float) { self.r = r; self.g = g; self.b = b }
}

public enum HologramCore {
    public static let maxObjects = 24

    // MARK: Model instructions

    /// The example in the rule: three objects, showing a number size, a per-axis size and a rotation.
    public static let example = "{\"title\":\"Snowman\",\"objects\":["
        + "{\"kind\":\"sphere\",\"pos\":[0,0.2,0],\"size\":0.4,\"color\":\"white\"},"
        + "{\"kind\":\"sphere\",\"pos\":[0,0.5,0],\"size\":0.28,\"color\":\"white\"},"
        + "{\"kind\":\"cone\",\"pos\":[0,0.5,0.16],\"size\":[0.06,0.14,0.06],\"rot\":[90,0,0],\"color\":\"orange\"}]}"

    /// The 3D view is left out of 0.8 and comes in 0.9, once it is really good (27 Dec 2026). False hides its buttons and
    /// keeps its rule from the model; the code and its tests stay.
    public static let offered = false

    /// Part of Canvas's standing rule (CanvasCore.standingRule): when 3D content is asked for, a scene instead of a page.
    public static let rule = "For a 3D object, animal, figure or scene, write instead one short sentence, then one ```json "
        + "block, no HTML, like " + example + " Kinds: box, sphere, cylinder, cone, torus, pyramid, text. pos [x,y,z]: "
        + "x -1..1 left to right, y 0..1 up from the floor, z -1..1 back to front; size one number or [w,h,d]; color a "
        + "name or #hex; optional rot [x,y,z] degrees, spin and orbit in turns per second, bob, glow, text. Build things from "
        + "several shapes, at most 24."

    // MARK: Finding a scene in a reply

    /// The scene in a reply: the last fenced block that reads as one, else the first bare {...}. Nil when nothing
    /// usable is left.
    public static func scene(in reply: String) -> HologramScene? { found(in: reply)?.scene }

    /// True when a reply looks like it meant to give a scene, so a reply with none usable can say so.
    public static func triedScene(_ reply: String) -> Bool {
        let l = reply.lowercased()
        return l.contains("```json") || (l.contains("{") && (l.contains("\"objects\"") || l.contains("\"kind\"")))
    }

    /// The reply as shown in the chat: the scene's block becomes one line, the words around it stay.
    public static func shownText(_ reply: String) -> String {
        guard let f = found(in: reply) else { return reply }
        let before = reply[..<f.range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let after = reply[f.range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let n = f.scene.objects.count
        let line = "[3D scene" + (f.scene.title.map { ": " + $0 } ?? "") + ", \(n) object\(n == 1 ? "" : "s")]"
        return [before, line, after].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    static func found(in reply: String) -> (scene: HologramScene, range: Range<String.Index>)? {
        guard reply.contains("{") || reply.contains("[") else { return nil }
        for block in fences(in: reply).reversed() {
            if let s = parse(String(reply[block.body])) { return (s, block.whole) }
        }
        if let open = reply.firstIndex(of: "{") {
            let end = balancedEnd(reply, from: open) ?? reply.endIndex
            if let s = parse(String(reply[open..<end])) { return (s, open..<end) }
        }
        return nil
    }

    /// Fenced blocks: json, js or unnamed ones, or any whose code starts with { or [. One cut off counts too.
    static func fences(in reply: String) -> [(whole: Range<String.Index>, body: Range<String.Index>)] {
        var out: [(Range<String.Index>, Range<String.Index>)] = []
        var pos = reply.startIndex
        while let open = reply.range(of: "```", range: pos..<reply.endIndex) {
            let lineEnd = reply[open.upperBound...].firstIndex(of: "\n") ?? reply.endIndex
            let lang = reply[open.upperBound..<lineEnd].trimmingCharacters(in: .whitespaces).lowercased()
            let start = lineEnd < reply.endIndex ? reply.index(after: lineEnd) : lineEnd
            let close = reply.range(of: "```", range: start..<reply.endIndex)
            let body = start..<(close?.lowerBound ?? reply.endIndex)
            let end = close?.upperBound ?? reply.endIndex
            pos = end
            let first = reply[body].first { !$0.isWhitespace }
            if ["json", "json5", "js", "javascript", ""].contains(lang) || first == "{" || first == "[" {
                out.append((open.lowerBound..<end, body))
            }
        }
        return out
    }

    /// Just past the } that closes the { at `open`, minding strings; nil when it is never closed.
    static func balancedEnd(_ s: String, from open: String.Index) -> String.Index? {
        var depth = 0, quote: Character?, escaped = false
        var i = open
        while i < s.endIndex {
            let c = s[i]
            if let q = quote {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "{" || c == "[" {
                depth += 1
            } else if c == "}" || c == "]" {
                depth -= 1
                if depth == 0 { return s.index(after: i) }
            }
            i = s.index(after: i)
        }
        return nil
    }

    // MARK: Reading the JSON

    /// Reads a scene from JSON text: JSON5 is allowed (trailing commas, comments, single quotes, bare keys), and text
    /// cut off by the reply limit keeps the objects that were finished.
    public static func parse(_ text: String) -> HologramScene? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.first == "{" || t.first == "[" else { return nil }
        if let any = json(t), let s = scene(from: any) { return s }
        for cut in repairs(of: t) {
            if let any = json(cut), let s = scene(from: any) { return s }
        }
        return nil
    }

    static func json(_ text: String) -> Any? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.json5Allowed, .fragmentsAllowed])
    }

    /// Text cut off mid-scene, closed after each of its last few finished objects, newest first.
    static func repairs(of t: String) -> [String] {
        var stack: [Character] = [], quote: Character?, escaped = false
        var cuts: [String] = []
        var i = t.startIndex
        while i < t.endIndex {
            let c = t[i]
            if let q = quote {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "{" || c == "[" {
                stack.append(c)
            } else if c == "}" || c == "]" {
                if !stack.isEmpty { stack.removeLast() }
                if c == "}", !stack.isEmpty {
                    let closers = stack.reversed().map { $0 == "{" ? "}" : "]" }.joined()
                    cuts.append(String(t[...i]) + closers)
                }
            }
            i = t.index(after: i)
        }
        return Array(cuts.suffix(4).reversed())
    }

    static func scene(from any: Any) -> HologramScene? {
        var top: [String: Any] = [:]
        var list: [Any]?
        if let d = any as? [String: Any] {
            top = lowered(d)
            if let inner = top["scene"] as? [String: Any], top["objects"] == nil { top = lowered(inner) }
            list = ["objects", "shapes", "items", "parts", "children"].lazy.compactMap { top[$0] as? [Any] }.first
        } else if let a = any as? [Any] {
            list = a
        }
        guard let list else { return nil }
        var objects: [HologramObject] = []
        for (n, item) in list.enumerated() where objects.count < maxObjects {
            if let d = item as? [String: Any], let o = object(from: lowered(d), index: n) { objects.append(o) }
        }
        guard !objects.isEmpty else { return nil }
        let title = (top["title"] as? String ?? top["name"] as? String).map { String($0.prefix(60)) }
            .flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        let moodWord = (top["mood"] ?? top["background"] ?? top["bg"]) as? String
        let mood = moodWord.flatMap { HologramScene.Mood(rawValue: $0.lowercased()) } ?? .dark
        return HologramScene(title: title, mood: mood, spin: clamp(number(top["spin"]) ?? 0, -1, 1), objects: objects)
    }

    static let kindWords: [String: HologramObject.Kind] = [
        "box": .box, "cube": .box, "block": .box, "plane": .box, "slab": .box, "rect": .box, "cuboid": .box,
        "sphere": .sphere, "ball": .sphere, "ellipsoid": .sphere, "orb": .sphere, "egg": .sphere,
        "cylinder": .cylinder, "tube": .cylinder, "rod": .cylinder, "pipe": .cylinder, "disc": .cylinder,
        "disk": .cylinder, "capsule": .cylinder, "line": .cylinder,
        "cone": .cone, "torus": .torus, "ring": .torus, "donut": .torus, "doughnut": .torus, "arc": .torus,
        "pyramid": .pyramid, "tetrahedron": .pyramid, "text": .text, "label": .text,
        "tree": .tree, "christmastree": .tree, "christmas tree": .tree, "fir": .tree, "spruce": .tree, "pine": .tree,
    ]

    static func object(from d: [String: Any], index: Int) -> HologramObject? {
        guard let word = (d["kind"] ?? d["type"] ?? d["shape"] ?? d["k"]) as? String,
              let kind = kindWords[word.lowercased().trimmingCharacters(in: .whitespaces)] else { return nil }
        let text = String(((d["text"] ?? d["label"]) as? String ?? "").prefix(40))
        if kind == .text && text.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        let defaultSize: Float = kind == .text ? 0.15 : 0.3
        var size = vector(d["size"] ?? d["scale"] ?? d["s"] ?? d["dims"], fill: nil) ?? SIMD3(repeating: defaultSize)
        if let r = number(d["radius"] ?? d["r"]), d["size"] == nil { size = SIMD3(repeating: r * 2) }
        if kind == .box && word.lowercased() == "plane" && d["size"] == nil { size.y = 0.02 }
        size = SIMD3(clamp(size.x, 0.005, 2), clamp(size.y, 0.005, 2), clamp(size.z, 0.005, 2))
        let rawPos = vector(d["pos"] ?? d["position"] ?? d["p"] ?? d["at"] ?? d["xyz"], fill: [0, size.y / 2, 0])
        let pos = rawPos ?? SIMD3(0, size.y / 2, 0)
        var o = HologramObject(kind: kind, position: SIMD3(clamp(pos.x, -1, 1), clamp(pos.y, 0, 1), clamp(pos.z, -1, 1)),
                               size: size, color: color(d["color"] ?? d["colour"] ?? d["c"]) ?? palette[index % palette.count])
        if let r = vector(d["rot"] ?? d["rotation"] ?? d["rotate"], fill: [0, 0, 0], single: .y) {
            o.rotation = SIMD3(wrap(r.x), wrap(r.y), wrap(r.z))
        }
        o.spin = clamp(number(d["spin"]) ?? 0, -2, 2)
        o.orbit = clamp(number(d["orbit"]) ?? 0, -1, 1)
        o.bob = clamp(number(d["bob"]) ?? 0, 0, 0.3)
        o.glow = flag(d["glow"] ?? d["emissive"] ?? d["light"])
        o.text = kind == .text ? text : ""
        o.tube = clamp(number(d["tube"] ?? d["thickness"]) ?? 0.2, 0.02, 0.45)
        o.arc = clamp(number(d["arc"] ?? d["sweep"]) ?? 360, 10, 360)
        return o
    }

    // MARK: Values

    static func lowered(_ d: [String: Any]) -> [String: Any] {
        Dictionary(d.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
    }

    static func clamp(_ v: Float, _ lo: Float, _ hi: Float) -> Float { v.isFinite ? min(max(v, lo), hi) : lo }
    static func wrap(_ deg: Float) -> Float { deg.isFinite ? deg.truncatingRemainder(dividingBy: 360) : 0 }

    /// A number, or a string holding one ("0.5", "45deg").
    static func number(_ v: Any?) -> Float? {
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.floatValue.isFinite ? n.floatValue : nil }
        if let s = v as? String {
            let digits = s.trimmingCharacters(in: .whitespaces).prefix { "+-.0123456789eE".contains($0) }
            return Float(digits).flatMap { $0.isFinite ? $0 : nil }
        }
        return nil
    }

    static func flag(_ v: Any?) -> Bool {
        if let b = v as? Bool { return b }
        if let s = v as? String { return ["true", "yes", "on", "1"].contains(s.lowercased()) }
        return (number(v) ?? 0) != 0
    }

    enum Axis { case x, y, z }

    /// [x, y, z] (missing ones from `fill`, else from the first), {"x":..}, or "x, y, z". One number: the same on each
    /// axis without `fill` (a size), only `single`'s axis with it (a rotation), else nil (a position is not one number).
    /// Nil when nothing reads as a number.
    static func vector(_ v: Any?, fill: [Float]?, single: Axis? = nil) -> SIMD3<Float>? {
        guard let v else { return nil }
        var parts: [Float?]
        if let a = v as? [Any] {
            parts = a.prefix(3).map { number($0) }
        } else if let d = v as? [String: Any] {
            let l = lowered(d)
            parts = [number(l["x"] ?? l["w"] ?? l["width"]), number(l["y"] ?? l["h"] ?? l["height"]),
                     number(l["z"] ?? l["d"] ?? l["depth"])]
        } else if let s = v as? String, s.contains(",") || s.contains(" ") {
            parts = s.split(whereSeparator: { $0 == "," || $0 == " " }).prefix(3).map { number(String($0)) }
        } else if let n = number(v) {
            if let single, let fill {
                var f = SIMD3(fill[0], fill[1], fill[2])
                switch single { case .x: f.x = n; case .y: f.y = n; case .z: f.z = n }
                return f
            }
            return fill == nil ? SIMD3(repeating: n) : nil
        } else {
            return nil
        }
        guard parts.contains(where: { $0 != nil }) else { return nil }
        let base = fill ?? [parts.compactMap { $0 }.first ?? 0.3, parts.compactMap { $0 }.first ?? 0.3, parts.compactMap { $0 }.first ?? 0.3]
        func at(_ i: Int) -> Float { i < parts.count ? (parts[i] ?? base[i]) : base[i] }
        return SIMD3(at(0), at(1), at(2))
    }

    /// Colours given no colour of their own, in turn.
    static let palette: [HologramColor] = [
        HologramColor(1, 0.41, 0.71), HologramColor(0.55, 0.8, 1), HologramColor(1, 0.8, 0.3),
        HologramColor(0.6, 0.9, 0.5), HologramColor(0.85, 0.7, 1),
    ]

    static let colorNames: [String: UInt32] = [
        "white": 0xF4F4F4, "black": 0x1C1C1E, "gray": 0x8E8E93, "grey": 0x8E8E93, "silver": 0xC7C7CC,
        "darkgray": 0x48484A, "darkgrey": 0x48484A, "lightgray": 0xD1D1D6, "lightgrey": 0xD1D1D6,
        "red": 0xE53935, "darkred": 0x8B1A1A, "orange": 0xFF8C1A, "ginger": 0xE07B2E, "amber": 0xFFB300,
        "yellow": 0xFFD60A, "gold": 0xE6B422, "cream": 0xFFF3D6, "beige": 0xE8D8B8, "tan": 0xD2B48C,
        "brown": 0x8B5A2B, "chocolate": 0x5D3A1A, "wood": 0xA0703C, "green": 0x34C759, "lime": 0x9BE13C,
        "darkgreen": 0x1F6B33, "olive": 0x808000, "teal": 0x1FA89A, "cyan": 0x32D7F0, "aqua": 0x32D7F0,
        "blue": 0x2F7BFF, "navy": 0x1B2A6B, "skyblue": 0x87CEEB, "lightblue": 0xA7D3FF, "purple": 0x9B59D0,
        "violet": 0x8F5BFF, "lavender": 0xE6B8FF, "magenta": 0xFF00FF, "pink": 0xFF8FC7, "hotpink": 0xFF69B4,
        "rose": 0xFF6F91, "coral": 0xFF7F50, "salmon": 0xFA8072, "peach": 0xFFC09A, "maroon": 0x800000,
        "ivory": 0xFFFFF0, "copper": 0xB87333, "bronze": 0xA97142, "glass": 0xBFE6FF, "ice": 0xD6F4FF,
        "crystal": 0xC9E8FF, "emerald": 0x2ECC71, "ruby": 0xE0115F, "sapphire": 0x0F52BA, "amethyst": 0x9966CC,
    ]

    /// A colour name ("Dark Grey", "sky blue"), #rgb, #rrggbb (with or without #), or [r, g, b] in 0...1 or 0...255.
    public static func color(_ v: Any?) -> HologramColor? {
        if let a = v as? [Any] {
            let n = a.prefix(3).compactMap { number($0) }
            guard n.count == 3 else { return nil }
            let k: Float = n.contains { $0 > 1 } ? 255 : 1
            return HologramColor(clamp(n[0] / k, 0, 1), clamp(n[1] / k, 0, 1), clamp(n[2] / k, 0, 1))
        }
        guard var s = (v as? String)?.lowercased().trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if let hex = colorNames[s.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")] {
            return rgb(hex)
        }
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        if s.count == 8 { s = String(s.prefix(6)) }   // #rrggbbaa: the alpha is left out
        guard s.count == 6, let value = UInt32(s, radix: 16) else { return nil }
        return rgb(value)
    }

    static func rgb(_ v: UInt32) -> HologramColor {
        HologramColor(Float((v >> 16) & 0xFF) / 255, Float((v >> 8) & 0xFF) / 255, Float(v & 0xFF) / 255)
    }
}
