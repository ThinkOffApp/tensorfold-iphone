import Foundation

/// "How is your environment?": a question the phone answers from its own sensors, read just before the reply.
public enum EnvironmentQuestion {
    static let phrases = [
        "environment", "surroundings", "where are you", "where you are", "your location", "where is this phone",
        "altitude", "elevation", "how high", "air pressure", "barometer", "temperature", "how hot", "how cold",
        "how warm", "weather", "how bright", "light level",
    ]

    public static func matches(_ text: String) -> Bool {
        let t = text.lowercased()
        return phrases.contains { t.contains($0) }
    }
}

/// One reading of the phone's sensors, as the model is told it. Nil fields were not measured; `missing` says why.
public struct EnvironmentReading: Equatable, Sendable {
    /// City and country from a lookup (only with Web search on); nil means coordinates only.
    public var place: String?
    public var latitude: Double?
    public var longitude: Double?
    public var gpsAltitude: Double?
    public var gpsAltitudeAccuracy: Double?
    /// Air pressure in hectopascals (barometer).
    public var pressureHPa: Double?
    /// Speed over ground in m/s from GPS (negative or nil: unknown).
    public var speed: Double?
    /// Light level in lux (Android light sensor).
    public var lightLux: Double?
    public var batteryPercent: Int?
    public var charging: Bool?
    /// The phone's own (battery) temperature in Celsius, where the phone reports it: not the air's.
    public var phoneTemperatureC: Double?
    /// iPhone heat state in words (normal, warm, hot, very hot).
    public var phoneHeat: String?
    public var localTime: String
    public var missing: [String] = []

    public init(localTime: String) { self.localTime = localTime }

    /// Altitude from air pressure with the standard atmosphere (1013.25 hPa at sea level); weather moves it by tens
    /// of metres.
    public static func pressureAltitude(hPa: Double) -> Double {
        44330 * (1 - pow(hPa / 1013.25, 1 / 5.255))
    }

    static func coord(_ v: Double, _ pos: String, _ neg: String) -> String {
        String(format: "%.1f %@", abs(v), v >= 0 ? pos : neg)
    }

    public func forModel() -> String {
        var parts: [String] = []
        if let lat = latitude, let lon = longitude {
            let coords = Self.coord(lat, "N", "S") + ", " + Self.coord(lon, "E", "W")
            parts.append(place.map { "near \($0) (\(coords))" } ?? "near \(coords) (no city name: Web search is off)")
        }
        if let alt = gpsAltitude {
            parts.append("GPS altitude \(Int(alt.rounded())) m" + (gpsAltitudeAccuracy.map { " (within \(Int($0.rounded())) m)" } ?? ""))
        }
        if let p = pressureHPa {
            parts.append(String(format: "air pressure %.0f hPa, about %d m above sea level by pressure", p,
                                Int(Self.pressureAltitude(hPa: p).rounded())))
        }
        if let s = speed, s >= 0 { parts.append(s < 0.5 ? "not moving" : String(format: "moving at %.0f km/h", s * 3.6)) }
        if let lux = lightLux { parts.append("light \(Int(lux.rounded())) lux (\(Self.lightWords(lux)))") }
        if let b = batteryPercent { parts.append("battery \(b)%" + (charging.map { $0 ? ", charging" : ", not charging" } ?? "")) }
        if let t = phoneTemperatureC { parts.append(String(format: "the phone itself is at %.0f °C (its battery, not the air)", t)) }
        if let h = phoneHeat { parts.append("the phone is running \(h)") }
        parts.append("\(localTime) local time")
        var text = "[Phone sensors, read just now: " + parts.joined(separator: "; ") + "."
        text += " This phone has no air thermometer, so it cannot tell the room or outdoor temperature."
        if !missing.isEmpty { text += " Not available: " + missing.joined(separator: ", ") + "." }
        text += " Answer from these readings only, in a few spoken sentences.]"
        return text
    }

    static func lightWords(_ lux: Double) -> String {
        switch lux {
        case ..<10: return "dark"
        case ..<200: return "dim indoor light"
        case ..<1000: return "bright indoor light"
        case ..<10000: return "daylight"
        default: return "bright sunlight"
        }
    }
}
