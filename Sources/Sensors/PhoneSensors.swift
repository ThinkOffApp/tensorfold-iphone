// Hidden in TestFlight builds: compiled only when the SENSORS_ENABLED build setting is YES (see project.yml).
#if os(iOS) && SENSORS_ENABLED
import AVFoundation
import CoreLocation
import SoundAnalysis
import SwiftUI
import UserNotifications

/// Foreground sound listening. Raw audio is analyzed locally and is never saved.
final class LocalSoundListener: NSObject, SNResultsObserving {
    private let audio = AVAudioEngine()
    private let analysisQueue = DispatchQueue(label: "localfrontier.sound")
    private var analyzer: SNAudioStreamAnalyzer?
    private var installedTap = false
    var onEvent: ((String, Double) -> Void)?
    var onError: ((String) -> Void)?
    func start() throws {
        stop()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [.mixWithOthers])
        try session.setActive(true)
        do {
            let format = audio.inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else { throw CocoaError(.coderInvalidValue) }
            let stream = SNAudioStreamAnalyzer(format: format)
            let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
            try stream.add(request, withObserver: self)
            analyzer = stream
            audio.inputNode.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, time in
                guard let self else { return }
                // Analyze synchronously on the tap callback: the borrowed audio buffer cannot escape its lifetime.
                self.analysisQueue.sync { stream.analyze(buffer, atAudioFramePosition: time.sampleTime) }
            }
            installedTap = true
            audio.prepare(); try audio.start()
        } catch { stop(); throw error }
    }
    func stop() {
        let ownedSession = installedTap || audio.isRunning
        if installedTap { audio.inputNode.removeTap(onBus: 0); installedTap = false }
        audio.stop()
        analysisQueue.sync { analyzer?.removeAllRequests(); analyzer = nil }
        if ownedSession { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }
    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        let allowed = ["door_bell", "smoke_detector", "baby_crying", "water", "water_tap_faucet"]
        guard let best = result.classifications.first(where: { allowed.contains($0.identifier) }) else { return }
        onEvent?(best.identifier, best.confidence)
    }
    func request(_ request: SNRequest, didFailWithError error: Error) { onError?(error.localizedDescription) }
    func requestDidComplete(_ request: SNRequest) {}
}

@MainActor
final class PhoneSensors: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    @Published private(set) var listening = false
    @Published private(set) var location: CLLocation?
    @Published private(set) var status = "Sensors are off. Enable only what you want to use."
    @Published private(set) var notes: [PlaceNote] = []
    @Published private(set) var reminders: [PlaceReminder] = []
    @Published private(set) var backgroundPlaces = false
    var isModelReady: (() -> Bool)?
    var onModelEvent: ((String) -> Void)?
    private let sounds = LocalSoundListener()
    /// Hand sonar (experimental): owned here so it keeps feeding Canvas pages after its screen closes, and so it and
    /// sound listening never hold the microphone at the same time.
    let sonar = HandSonarModel()
    private var soundGate = SoundEventGate()
    private let places = CLLocationManager()
    private var store: PlaceStore?
    private var locationAction: (() -> Void)?
    /// Callers of `fix()` waiting for the next location (or nil on failure or after 12 s).
    private var fixWaiters: [CheckedContinuation<CLLocation?, Never>] = []
    private var active = true
    private var soundGeneration = 0

    override init() {
        super.init()
        do {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            store = try PlaceStore(directory: base.appendingPathComponent("PlaceMemory"))
            refresh()
        } catch { status = "Place memory could not be opened: \(error.localizedDescription)" }
        backgroundPlaces = UserDefaults.standard.bool(forKey: "tf.sensors.regionReminders")
        places.delegate = self
        places.desiredAccuracy = kCLLocationAccuracyHundredMeters
        sounds.onEvent = { [weak self] label, confidence in
            Task { @MainActor in self?.sound(label, confidence: confidence) }
        }
        sounds.onError = { [weak self] error in
            Task { @MainActor in self?.stopSounds(); self?.status = "Sound analysis stopped: \(error)" }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(interrupted), name: AVAudioSession.interruptionNotification, object: nil)
        sonar.willStart = { [weak self] in self?.stopSounds() }
    }
    private func refresh() { notes = store?.archive.notes ?? []; reminders = store?.archive.reminders ?? [] }
    func startSounds() async {
        guard !listening, isModelReady?() == true else { status = "Load the model and finish voice chat before sound listening."; return }
        soundGeneration += 1
        let generation = soundGeneration
        sonar.stop()
        listening = true
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard generation == soundGeneration, listening else { return }
        guard allowed, active, isModelReady?() == true else {
            listening = false; status = "Microphone permission and an idle model are required for sound listening."; return
        }
        do { try sounds.start(); status = "Listening locally. Stop to release the microphone. This is not a safety alarm service." }
        catch { listening = false; status = "Cannot start sound listening: \(error.localizedDescription)" }
    }
    func stopSounds() {
        soundGeneration += 1
        if listening { sounds.stop(); listening = false }
    }
    private func sound(_ label: String, confidence: Double) {
        guard listening, active, soundGate.accept(label, confidence: confidence, at: Date(), modelReady: isModelReady?() == true) else { return }
        // Release the microphone before the model or speech output runs. User starts listening again explicitly.
        stopSounds()
        status = "Heard \(label.replacingOccurrences(of: "_", with: " ")) (\(Int(confidence * 100))%). Listening stopped."
        onModelEvent?("Local sound classifier reports \(label.replacingOccurrences(of: "_", with: " ")) at \(Int(confidence * 100))% confidence. This may be mistaken. Give one short useful suggestion; do not claim to have heard details or act without confirmation.")
    }
    @objc private func interrupted() { stopSounds(); status = "Sound listening stopped by an audio interruption." }
    func sceneActive(_ value: Bool) {
        active = value
        if !value { stopSounds(); sonar.stop() }
    }
    func requestLocation(then action: (() -> Void)? = nil) {
        locationAction = action
        switch places.authorizationStatus {
        case .notDetermined: places.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse: places.requestLocation()
        default: locationAction = nil; status = "Allow location in Settings to use place memory."
        }
    }
    /// One location for a model tool: a recent one if there is one, otherwise the next fix (nil when denied or slow).
    @MainActor func fix() async -> CLLocation? {
        if let here = location, abs(here.timestamp.timeIntervalSinceNow) < 30 { return here }
        return await withCheckedContinuation { waiter in
            fixWaiters.append(waiter)
            guard fixWaiters.count == 1 else { return }
            switch places.authorizationStatus {
            case .notDetermined: places.requestWhenInUseAuthorization()
            case .authorizedAlways, .authorizedWhenInUse: places.requestLocation()
            default: resolveFix(nil); return
            }
            fixLimit = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(12))
                if !Task.isCancelled { self?.resolveFix(nil) }
            }
        }
    }
    /// Ends the wait of the request it was started for, not of a later one.
    private var fixLimit: Task<Void, Never>?
    private func resolveFix(_ point: CLLocation?) {
        fixLimit?.cancel()
        fixLimit = nil
        let waiting = fixWaiters
        fixWaiters = []
        for waiter in waiting { waiter.resume(returning: point) }
    }

    /// The model's location tools. Everything stays on the phone: no address lookup, only saved places and the compass.
    @MainActor func runTool(_ call: AgentToolsCore.Call) async -> AgentToolsCore.ToolOutcome {
        let action: AgentToolsCore.ValidatedAction
        switch AgentToolsCore.validate(call) {
        case .failure(let error): return .refused(error.message)
        case .success(let a): action = a
        }
        guard let here = await fix() else {
            return .refused("no location (allow location for LocalFrontier in Settings, or try again outside)")
        }
        let lat = here.coordinate.latitude, lon = here.coordinate.longitude
        func describe(_ note: PlaceNote) -> String {
            let metres = note.distance(latitude: lat, longitude: lon)
            if metres < 30 { return "\(note.text): right here" }
            let dir = PlaceMath.compass(PlaceMath.bearing(fromLatitude: lat, fromLongitude: lon,
                                                          toLatitude: note.latitude, toLongitude: note.longitude))
            return "\(note.text): \(PlaceMath.distanceText(metres)) \(dir)"
        }
        switch action {
        case .whereAmI:
            let saved = (store?.archive.notes ?? [])
                .sorted { $0.distance(latitude: lat, longitude: lon) < $1.distance(latitude: lat, longitude: lon) }
            var text = String(format: "Location %.5f, %.5f, accurate to %d m. No street names: the app looks nothing up online.",
                              lat, lon, Int(here.horizontalAccuracy))
            text += saved.isEmpty ? " No saved places yet (save_place saves one)."
                : " Saved places: " + saved.prefix(4).map(describe).joined(separator: "; ") + "."
            return AgentToolsCore.ToolOutcome(forModel: text, shown: "📍 " + (saved.first.map(describe) ?? String(format: "%.4f, %.4f", lat, lon)),
                                              needsAnswer: true)
        case .savePlace(let name):
            do {
                try store?.add(PlaceNote(text: name, latitude: lat, longitude: lon))
                refresh()
                return AgentToolsCore.ToolOutcome(forModel: "Saved \"\(name)\" here (accurate to \(Int(here.horizontalAccuracy)) m).",
                                                  shown: "📍 Saved: \(name)", needsAnswer: false)
            } catch { return .refused("could not save the place: \(error.localizedDescription)") }
        case .findPlace(let name):
            guard let note = store?.find(name) else {
                let names = (store?.archive.notes ?? []).suffix(8).map(\.text).joined(separator: ", ")
                return AgentToolsCore.ToolOutcome(
                    forModel: "No saved place called \"\(name)\"." + (names.isEmpty ? " Nothing is saved yet." : " Saved: \(names)."),
                    shown: "📍 No place \"\(name)\"", needsAnswer: true)
            }
            let age = RelativeDateTimeFormatter().localizedString(for: note.createdAt, relativeTo: Date())
            return AgentToolsCore.ToolOutcome(forModel: describe(note) + " (saved \(age)).", shown: "📍 " + describe(note), needsAnswer: true)
        case .remindAtPlace(let place, let text):
            let target: (Double, Double)
            if ["here", "this place", "current location"].contains(place.lowercased()) { target = (lat, lon) }
            else if let note = store?.find(place) { target = (note.latitude, note.longitude) }
            else { return .refused("no saved place called \(place); save it there first with save_place") }
            guard backgroundPlaces, places.authorizationStatus == .authorizedAlways else {
                enableRegionReminders()
                return AgentToolsCore.ToolOutcome(
                    forModel: "Not set yet: place reminders need location set to Always and notifications on. iOS is asking now; once allowed, ask again.",
                    shown: "📍 Allow Always location, then ask again", needsAnswer: true)
            }
            let before = reminders.count
            addReminder(text, latitude: target.0, longitude: target.1)
            guard reminders.count > before else { return .refused(status) }
            return AgentToolsCore.ToolOutcome(forModel: "Set: on arriving at \(place) the phone will show \"\(text)\".",
                                              shown: "⏰📍 \(place): \(text)", needsAnswer: false)
        default:
            return .refused("not a location tool")
        }
    }

    func enableRegionReminders() {
        guard CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else { status = "Region reminders are unavailable on this device."; return }
        status = "Region reminders need Always location and notification permission; enable both when asked."
        backgroundPlaces = true
        UserDefaults.standard.set(true, forKey: "tf.sensors.regionReminders")
        if places.authorizationStatus == .authorizedWhenInUse { places.requestAlwaysAuthorization() }
        else if places.authorizationStatus == .notDetermined { places.requestWhenInUseAuthorization() }
        restoreRegions()
        Task {
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            if !granted { status = "Allow notifications to receive place reminders." }
        }
    }
    func disableRegionReminders() {
        backgroundPlaces = false
        UserDefaults.standard.set(false, forKey: "tf.sensors.regionReminders")
        for region in places.monitoredRegions where region.identifier.hasPrefix("lf.place.") { places.stopMonitoring(for: region) }
        status = "Region monitoring stopped. Saved reminders remain local."
    }
    func saveHere(_ text: String, photo: Data?) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { status = "Write a note first."; return }
        requestLocation { [weak self] in
            guard let self, let here = self.location, let store = self.store else { return }
            do {
                try store.add(PlaceNote(text: text, latitude: here.coordinate.latitude, longitude: here.coordinate.longitude), photo: photo)
                self.refresh(); self.status = "Saved this place on your phone."
            } catch { self.status = "Could not save place: \(error.localizedDescription)" }
        }
    }
    func addReminder(_ text: String, latitude: Double, longitude: Double) {
        guard backgroundPlaces, places.authorizationStatus == .authorizedAlways else {
            status = "Enable region reminders and allow Always location first. No reminder was created."; return
        }
        guard reminders.count < 20 else { status = "The 20 place-reminder limit is reached."; return }
        do {
            let reminder = PlaceReminder(text: text, latitude: latitude, longitude: longitude)
            try store?.add(reminder); refresh(); restoreRegions()
            status = "Reminder saved. It fires on a future entry into the region; delivery timing is controlled by iOS."
        } catch { status = "Could not save reminder: \(error.localizedDescription)" }
    }
    func findHere() {
        requestLocation { [weak self] in
            guard let self, let here = self.location else { return }
            let found = self.store?.nearby(latitude: here.coordinate.latitude, longitude: here.coordinate.longitude) ?? []
            guard !found.isEmpty else { self.status = "No saved notes within 300 metres."; return }
            self.status = found.map { "\($0.text) (\(Int($0.distance(latitude: here.coordinate.latitude, longitude: here.coordinate.longitude))) m)" }.joined(separator: "\n")
        }
    }
    func erasePlaces() {
        disableRegionReminders()
        do { try store?.erase(); refresh(); status = "Local place notes, photos and reminders deleted." }
        catch { status = "Could not erase place data: \(error.localizedDescription)" }
    }
    private func restoreRegions() {
        guard backgroundPlaces, places.authorizationStatus == .authorizedAlways else { return }
        for reminder in reminders {
            let region = CLCircularRegion(center: CLLocationCoordinate2D(latitude: reminder.latitude, longitude: reminder.longitude), radius: min(reminder.radius, places.maximumRegionMonitoringDistance), identifier: "lf.place." + reminder.id.uuidString)
            region.notifyOnEntry = true; region.notifyOnExit = false
            places.startMonitoring(for: region)
        }
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways {
            if locationAction != nil || !fixWaiters.isEmpty { manager.requestLocation() }
            if backgroundPlaces && manager.authorizationStatus == .authorizedWhenInUse { manager.requestAlwaysAuthorization() }
            restoreRegions()
        } else if manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted {
            locationAction = nil; resolveFix(nil); disableRegionReminders(); status = "Location permission was denied."
        }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let point = locations.last, point.horizontalAccuracy >= 0, point.horizontalAccuracy <= 1000 {
            if point.horizontalAccuracy <= 250 { location = point }
            resolveFix(point)
        }
        guard let point = locations.last, point.horizontalAccuracy >= 0, point.horizontalAccuracy <= 250,
              abs(point.timestamp.timeIntervalSinceNow) < 60 else { status = "No recent location accurate to 250 m yet. Try again outside."; locationAction = nil; return }
        location = point; let action = locationAction; locationAction = nil; action?()
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) { locationAction = nil; resolveFix(nil); status = "Location failed: \(error.localizedDescription)" }
    func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        guard backgroundPlaces, let reminder = reminders.first(where: { "lf.place." + $0.id.uuidString == region.identifier }) else { return }
        let content = UNMutableNotificationContent(); content.title = "Place reminder"; content.body = reminder.text; content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: region.identifier, content: content, trigger: nil))
        status = reminder.text
        // Reminders notify only; never wake the model or execute tools while the app is in the background.
    }
    func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError error: Error) { status = "Region monitoring failed: \(error.localizedDescription)" }
}
#endif
