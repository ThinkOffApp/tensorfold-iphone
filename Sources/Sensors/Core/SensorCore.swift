import Foundation

/// Gate model wakeups, not the sound classifier's continuous analysis windows.
public struct SoundEventGate {
    private var last: [String: Date] = [:]
    public init() {}
    public mutating func accept(_ label: String, confidence: Double, at now: Date, modelReady: Bool) -> Bool {
        guard modelReady, confidence.isFinite, confidence >= 0.85 else { return false }
        guard now.timeIntervalSince(last[label] ?? .distantPast) >= 60 else { return false }
        last[label] = now
        return true
    }
}

public struct PlaceNote: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var text: String
    public var latitude: Double
    public var longitude: Double
    public var createdAt = Date()
    public var photoName: String?
    public init(text: String, latitude: Double, longitude: Double, photoName: String? = nil) {
        self.text = text; self.latitude = latitude; self.longitude = longitude; self.photoName = photoName
    }
    public func distance(latitude: Double, longitude: Double) -> Double {
        let r = Double.pi / 180
        let a = sin((latitude - self.latitude) * r / 2)
        let b = sin((longitude - self.longitude) * r / 2)
        let h = a*a + cos(self.latitude*r)*cos(latitude*r)*b*b
        return 6_371_000 * 2 * asin(sqrt(min(1, max(0, h))))
    }
}

public struct PlaceReminder: Codable, Identifiable {
    public var id = UUID()
    public var text: String
    public var latitude: Double
    public var longitude: Double
    public var radius: Double
    public init(text: String, latitude: Double, longitude: Double, radius: Double = 200) {
        self.text = text; self.latitude = latitude; self.longitude = longitude
        self.radius = min(1000, max(100, radius))
    }
}

/// Separate from agent notes: coordinates are only written following an explicit Save here action.
public final class PlaceStore {
    public struct Archive: Codable { public var notes: [PlaceNote] = []; public var reminders: [PlaceReminder] = [] }
    public let directory: URL
    public private(set) var archive: Archive
    public init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("places.json")
        if FileManager.default.fileExists(atPath: url.path) { archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: url)) }
        else { archive = Archive() }
    }
    private func write(_ value: Archive) throws {
        try JSONEncoder().encode(value).write(to: directory.appendingPathComponent("places.json"), options: .atomic)
        archive = value
    }
    public func add(_ note: PlaceNote, photo: Data? = nil) throws {
        guard note.latitude.isFinite, note.longitude.isFinite, abs(note.latitude) <= 90, abs(note.longitude) <= 180,
              !note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        var note = note
        if let photo {
            let name = note.id.uuidString + ".jpg"
            try photo.write(to: directory.appendingPathComponent(name), options: .atomic)
            note.photoName = name
        }
        var next = archive; next.notes.append(note)
        do { try write(next) } catch {
            if photo != nil, let name = note.photoName { try? FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
            throw error
        }
    }
    public func add(_ reminder: PlaceReminder) throws {
        guard reminder.latitude.isFinite, reminder.longitude.isFinite, abs(reminder.latitude) <= 90,
              abs(reminder.longitude) <= 180, !reminder.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var next = archive; next.reminders.append(reminder); try write(next)
    }
    public func removeReminder(_ id: UUID) throws {
        var next = archive; next.reminders.removeAll { $0.id == id }; try write(next)
    }
    public func nearby(latitude: Double, longitude: Double, radius: Double = 300) -> [PlaceNote] {
        archive.notes.filter { $0.distance(latitude: latitude, longitude: longitude) <= radius }
            .sorted { $0.distance(latitude: latitude, longitude: longitude) < $1.distance(latitude: latitude, longitude: longitude) }
    }
    /// The newest saved place with this name: an exact match first, then one that contains the name or is contained in it.
    public func find(_ name: String) -> PlaceNote? {
        let key = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        let newest = archive.notes.reversed()
        return newest.first { $0.text.lowercased() == key }
            ?? newest.first { $0.text.lowercased().contains(key) || key.contains($0.text.lowercased()) }
    }
    public func erase() throws {
        let photos = archive.notes.compactMap(\.photoName)
        try write(Archive())
        for name in photos { try FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
    }
}

/// Distance and direction words for the location tools.
public enum PlaceMath {
    /// Initial bearing in degrees (0 = north, 90 = east) from one point to another.
    public static func bearing(fromLatitude a: Double, fromLongitude b: Double, toLatitude c: Double, toLongitude d: Double) -> Double {
        let r = Double.pi / 180
        let y = sin((d - b) * r) * cos(c * r)
        let x = cos(a * r) * sin(c * r) - sin(a * r) * cos(c * r) * cos((d - b) * r)
        let deg = atan2(y, x) / r
        return (deg + 360).truncatingRemainder(dividingBy: 360)
    }
    /// One of eight directions: north, north-east, east, ...
    public static func compass(_ degrees: Double) -> String {
        let names = ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"]
        let i = Int(((degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) + 22.5) / 45) % 8
        return names[i]
    }
    /// "40 m" under a kilometre (to 10 m), "1.2 km" up to 10 km, "35 km" beyond.
    public static func distanceText(_ metres: Double) -> String {
        if metres < 1000 { return "\(max(10, Int((metres / 10).rounded()) * 10)) m" }
        if metres < 10_000 { return String(format: "%.1f km", metres / 1000) }
        return "\(Int((metres / 1000).rounded())) km"
    }
}
