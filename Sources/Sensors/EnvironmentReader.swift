// Sensors builds only (SENSORS_ENABLED), like the rest of Sources/Sensors.
#if os(iOS) && SENSORS_ENABLED
import CoreLocation
import CoreMotion
import UIKit

/// "How is your environment?": one reading of this iPhone's sensors for the model (EnvironmentReading.forModel).
/// The city name is looked up online only when Web search is on; otherwise the model gets rounded coordinates.
@MainActor
enum EnvironmentReader {
    static let permissionNote = "Now LocalFrontier asks for permission to use location and motion, to tell you about "
        + "its surroundings. Your readings are not sent anywhere: they stay on this phone, with the AI running here. "
        + "Only with Web search on is the city name looked up online."

    /// iOS has not asked yet for location or motion (the barometer).
    static var willAskPermission: Bool {
        CLLocationManager().authorizationStatus == .notDetermined
            || (CMAltimeter.isRelativeAltitudeAvailable() && CMAltimeter.authorizationStatus() == .notDetermined)
    }

    /// The last reading, kept for face to face: location and barometer took over a second while the person waited
    /// (16 Dec 2026: "sensor query is quite slow"). On this phone only, 45 seconds at most.
    private static var kept: (reading: EnvironmentReading, here: CLLocation?, at: Date)?
    private static var place: (name: String, at: CLLocation)?

    /// Face to face calls this every half minute. Nothing is looked up online here, and nothing is asked of the person.
    static func prepare(sensors: PhoneSensors) async {
        guard !willAskPermission else { return }
        let (r, here) = await measure(sensors: sensors)
        kept = (r, here, Date())
    }

    static func read(sensors: PhoneSensors, online: Bool) async -> String {
        var r: EnvironmentReading
        let here: CLLocation?
        if let kept, Date().timeIntervalSince(kept.at) < 45 { (r, here) = (kept.reading, kept.here) } else { (r, here) = await measure(sensors: sensors) }
        if online, let here {
            if let place, place.at.distance(from: here) < 500 {
                r.place = place.name
            } else if let mark = try? await CLGeocoder().reverseGeocodeLocation(here).first {
                let parts = [mark.locality ?? mark.subAdministrativeArea ?? mark.administrativeArea, mark.country].compactMap { $0 }
                if !parts.isEmpty {
                    r.place = parts.joined(separator: ", ")
                    place = (parts.joined(separator: ", "), here)
                }
            }
        }
        let text = r.forModel()
        EventLog.add("environment reading: " + text)
        return text
    }

    private static func measure(sensors: PhoneSensors) async -> (EnvironmentReading, CLLocation?) {
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm"
        var r = EnvironmentReading(localTime: clock.string(from: Date()))
        async let pressure = pressureKPa()

        let fix = await sensors.fix()
        if let here = fix {
            r.latitude = here.coordinate.latitude
            r.longitude = here.coordinate.longitude
            if here.verticalAccuracy > 0 {
                r.gpsAltitude = here.altitude
                r.gpsAltitudeAccuracy = here.verticalAccuracy
            }
            if here.speed >= 0 { r.speed = here.speed }
        } else {
            r.missing.append("location (not allowed, or no fix yet)")
        }

        if let kPa = await pressure { r.pressureHPa = kPa * 10 } else { r.missing.append("air pressure") }

        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        if device.batteryLevel >= 0 { r.batteryPercent = Int((device.batteryLevel * 100).rounded()) }
        switch device.batteryState {
        case .charging, .full: r.charging = true
        case .unplugged: r.charging = false
        default: break
        }
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: r.phoneHeat = "cool"
        case .fair: r.phoneHeat = "warm"
        case .serious: r.phoneHeat = "hot"
        case .critical: r.phoneHeat = "very hot"
        @unknown default: break
        }
        return (r, fix)
    }

    /// One barometer reading in kilopascals, or nil after 3 s (no barometer, or Motion not allowed).
    static func pressureKPa() async -> Double? {
        guard CMAltimeter.isRelativeAltitudeAvailable() else { return nil }
        let altimeter = CMAltimeter()
        return await withCheckedContinuation { (done: CheckedContinuation<Double?, Never>) in
            var finished = false
            func finish(_ value: Double?) {
                guard !finished else { return }
                finished = true
                altimeter.stopRelativeAltitudeUpdates()
                done.resume(returning: value)
            }
            altimeter.startRelativeAltitudeUpdates(to: .main) { data, _ in finish(data?.pressure.doubleValue) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { finish(nil) }
        }
    }
}
#endif
