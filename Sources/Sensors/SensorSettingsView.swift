// Hidden in TestFlight builds: compiled only when the SENSORS_ENABLED build setting is YES (see project.yml).
#if os(iOS) && SENSORS_ENABLED
import PhotosUI
import SwiftUI

/// Settings > Experiments: what the phone's sensors can do, apart from the chat.
struct ExperimentsView: View {
    @ObservedObject var sensors: PhoneSensors

    var body: some View {
        NavigationStack {
            Form {
                Section("Sounds around you") {
                    Toggle("Listen for sounds", isOn: Binding(get: { sensors.listening }, set: { enabled in
                        if enabled { Task { await sensors.startSounds() } } else { sensors.stopSounds() }
                    }))
                    Text("Uses the microphone and Apple's local classifier. A confident doorbell, alarm, baby cry or water sound sends one short event to the ready model, then stops listening. No recordings are kept. Listening stops when you leave the app or use voice chat. This cannot replace a safety alarm.")
                        .font(.caption)
                }
                Section("Hand sonar (experimental)") {
                    NavigationLink("Open hand sonar") { HandSonarView(sonar: sensors.sonar) }
                    Text("The speaker chirps above most hearing and the microphones follow your hand by its echo. A shape on screen moves with it.")
                        .font(.caption)
                }
                Section("Status") { Text(sensors.status).textSelection(.enabled) }
            }
            .navigationTitle("Experiments")
        }
    }
}

/// The paperclip menu > Place memory: notes and reminders tied to a place.
struct PlaceMemoryView: View {
    @ObservedObject var sensors: PhoneSensors
    @State private var note = "Parked here"
    @State private var reminder = ""
    @State private var latitude = ""
    @State private var longitude = ""
    @State private var photo: PhotosPickerItem?
    @State private var photoData: Data?
    @State private var photoLoading = false
    @State private var confirmErase = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Place memory") {
                    TextField("Note, for example where you parked", text: $note)
                    PhotosPicker(selection: $photo, matching: .images) { Label(photoLoading ? "Loading photo…" : photoData == nil ? "Attach optional photo" : "Photo attached", systemImage: "photo") }
                    if photoData != nil || photoLoading { Button("Remove photo") { photo = nil; photoData = nil } }
                    Button("Save note here") { sensors.saveHere(note, photo: photoData) }.disabled(photoLoading)
                    Button("What did I note here? (within 300 m)") { sensors.findHere() }
                    Text("Location is requested only when you tap. Notes and optional photos stay in this app. \(sensors.notes.count) saved notes.").font(.caption)
                    ForEach(sensors.notes.reversed()) { place in
                        VStack(alignment: .leading) {
                            Text(place.text)
                            Text(String(format: "%.5f, %.5f", place.latitude, place.longitude)).font(.caption)
                            Button("Use this place for a reminder") {
                                latitude = String(place.latitude); longitude = String(place.longitude)
                            }.font(.caption)
                        }
                    }
                }
                Section("Remind me at a place") {
                    Toggle("Enable region reminders", isOn: Binding(get: { sensors.backgroundPlaces }, set: { enabled in
                        if enabled { sensors.enableRegionReminders() } else { sensors.disableRegionReminders() }
                    }))
                    TextField("Reminder, e.g. buy milk at the store", text: $reminder)
                    TextField("Destination latitude", text: $latitude).keyboardType(.numbersAndPunctuation)
                    TextField("Destination longitude", text: $longitude).keyboardType(.numbersAndPunctuation)
                    Button("Use current location as destination") { sensors.requestLocation() }
                    Button("Save entry reminder (200 m)") {
                        guard let lat = Double(latitude), let lon = Double(longitude) else { return }
                        sensors.addReminder(reminder, latitude: lat, longitude: lon)
                    }.disabled(reminder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || Double(latitude) == nil || Double(longitude) == nil)
                    Text("Choose a saved place above, or enter its coordinates. Requires Always location and notification permission. No background GPS polling. iOS controls delivery and may delay it; force-quitting can prevent delivery. A reminder shows a notification and never runs the model in the background. \(sensors.reminders.count) saved reminders.").font(.caption)
                }
                Section("Status") { Text(sensors.status).textSelection(.enabled) }
                Section {
                    Button("Delete all place notes, photos and reminders", role: .destructive) { confirmErase = true }
                }
            }
            .navigationTitle("Place memory")
            .confirmationDialog("Delete all local place data?", isPresented: $confirmErase, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { sensors.erasePlaces() }
            }
            .onChange(of: sensors.location) { _, value in
                guard let value else { return }
                latitude = String(value.coordinate.latitude); longitude = String(value.coordinate.longitude)
            }
            .onChange(of: photo) { _, selection in
                photoLoading = selection != nil
                Task {
                    let loaded = try? await selection?.loadTransferable(type: Data.self)
                    // Another photo was picked, or this one was removed, while it loaded.
                    guard photo == selection else { return }
                    photoLoading = false
                    guard let data = loaded, let image = UIImage(data: data) else { photoData = nil; return }
                    // Strip metadata and bound local storage; never retain the original photo asset.
                    let scale = min(1, 1280 / max(image.size.width, image.size.height))
                    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                    let resized = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
                    photoData = resized.jpegData(compressionQuality: 0.8)
                }
            }
        }
    }
}
#endif
