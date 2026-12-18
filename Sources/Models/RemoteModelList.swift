import Foundation

/// The app's side of the model list (`ModelList`): fetched once at start with a short timeout, kept on disk when it
/// is valid, and turned into the one manifest each model family is downloaded and checked with. Without a network,
/// or with a broken list, the last good copy is used, and without that the manifests bundled in the app.
enum RemoteModelList {
    static let defaultURL = URL(string: "https://models.localfrontier.app/models.json")!
    static let timeout: TimeInterval = 6

    /// The list's address, or in a debug build whatever TF_MODEL_LIST_URL in the launch environment says (a test server).
    static var url: URL {
        #if DEBUG
        if let text = ProcessInfo.processInfo.environment["TF_MODEL_LIST_URL"], let url = URL(string: text),
           url.scheme == "https" || url.scheme == "http" {
            return url
        }
        #endif
        return defaultURL
    }

    fileprivate static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ModelList", isDirectory: true)
    }
    private static var cacheURL: URL { folder.appendingPathComponent("models.json") }
    private static func keptURL(_ family: ModelFamily) -> URL {
        folder.appendingPathComponent("kept", isDirectory: true).appendingPathComponent(family.rawValue + ".manifest.json")
    }

    static var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    /// The last list that was fetched and passed every check, or nil.
    static func cached() -> ModelList? {
        cachedData().flatMap { try? ModelList.parse($0) }
    }

    /// The bytes of that list (its app section is read by AppUpdateCenter).
    static func cachedData() -> Data? { try? Data(contentsOf: cacheURL) }

    /// Asks for the list once. A valid answer is kept on disk and returned; anything else returns nil.
    static func fetch() async -> ModelList? {
        guard let data = try? await get(url), let list = try? ModelList.parse(data) else { return nil }
        save(data, to: cacheURL)
        return list
    }

    fileprivate static func save(_ data: Data, to url: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    fileprivate enum FetchProblem: Error { case status(Int) }

    fileprivate static func get(_ url: URL) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout * 2
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw FetchProblem.status(status) }
        return data
    }

    /// Manifests the list offers this build: entries for its version whose engine (model family) it has.
    static func listed(_ list: ModelList?) -> [String: ModelManifest] {
        list?.usable(appVersion: appVersion, families: Set(ModelFamily.own.map(\.rawValue))) ?? [:]
    }

    /// The manifest `family` is downloaded and checked with, given what the list offers (see `ModelList.choose`).
    /// A choice from the list is saved, so a model downloaded from one list still has its manifest after the list
    /// moves on.
    static func choose(_ family: ModelFamily, listed: ModelManifest?, documents: URL) -> ModelManifest? {
        let bundled = ModelDiscovery.bundledManifest(family)
        let kept = (try? ModelManifest.load(from: keptURL(family))).flatMap { $0.family == family.rawValue ? $0 : nil }
        let folders = ModelDiscovery.folders(for: family)
        let onDisk = !folders.isEmpty || [kept, bundled, listed].compactMap { $0 }.contains {
            let store = ModelStore(manifest: $0, documents: documents)
            return store.finalExists || store.partialExists
        }
        var pick = ModelList.choose(bundled: bundled, kept: kept, listed: listed, onDisk: onDisk) { m in
            let store = ModelStore(manifest: m, documents: documents)
            if store.finalComplete { return true }
            if store.partialExists, store.readState()?.revision == m.revision { return true }
            return folders.contains {
                let report = ModelCheck.sizes(dir: $0, manifest: m)
                return report.missing.isEmpty && report.wrongSize.isEmpty
            }
        }
        // The same files under new words (name, instructions): the list's words are the current ones.
        if family == .qwen4Listed, let listed, let p = pick, p.repo == listed.repo, p.revision == listed.revision,
           p.folder == listed.folder, p.files == listed.files { pick = listed }
        // Only a manifest from the list is kept. A new app version that bundles other files for a model still says
        // that the installed copy is from another version, as it did before there was a list.
        if pick == nil || pick == bundled {
            if kept != nil { try? FileManager.default.removeItem(at: keptURL(family)) }
        } else if let pick, pick != kept, let data = try? JSONEncoder().encode(pick) {
            try? FileManager.default.createDirectory(at: keptURL(family).deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? data.write(to: keptURL(family), options: .atomic)
        }
        return pick
    }
}

/// The manifest in use for each family, readable from any thread (the model discovery runs off the main thread).
/// Filled from the cached list on first use and replaced by `ModelDownloadCenter` when a fetched list changes one.
enum ActiveManifests {
    private static let lock = NSLock()
    private static var chosen: [ModelFamily: ModelManifest] = [:]
    /// Whether the extra model was looked for: most phones have none, and the screens ask often.
    private static var listedKnown = false

    static func manifest(_ family: ModelFamily) -> ModelManifest? {
        lock.lock()
        defer { lock.unlock() }
        if let m = chosen[family] { return m }
        if family == .qwen4Listed, listedKnown { return nil }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let listed = family == .qwen4Listed ? ListedModel.offered()
            : RemoteModelList.listed(RemoteModelList.cached())[family.rawValue]
        let m = RemoteModelList.choose(family, listed: listed, documents: documents)
        chosen[family] = m
        if family == .qwen4Listed { listedKnown = true }
        return m
    }

    static func set(_ family: ModelFamily, _ manifest: ModelManifest?) {
        lock.lock()
        chosen[family] = manifest
        if family == .qwen4Listed { listedKnown = true }
        lock.unlock()
    }
}

/// The model from a list the user added in Settings ("Model list address"). It is an extra beside the app's own
/// models, which still come from the app's own list: a second Qwen4 on the same engine (`ModelFamily.qwen4Listed`).
/// A model already on the phone stays when the address is changed or removed.
enum ListedModel {
    static let addressKey = "tf.modelListAddress"

    private static var cacheURL: URL { RemoteModelList.folder.appendingPathComponent("added.json") }

    /// The address as saved, or nil when none is.
    static var address: String? {
        get { UserDefaults.standard.string(forKey: addressKey).flatMap { $0.isEmpty ? nil : $0 } }
        set { UserDefaults.standard.set(newValue, forKey: addressKey) }
    }

    /// The manifest of the extra model in use, or nil when there is none.
    static var manifest: ModelManifest? { ActiveManifests.manifest(.qwen4Listed) }

    /// What the last good copy of the user's list offers.
    static func offered() -> ModelManifest? {
        guard address != nil, let data = try? Data(contentsOf: cacheURL), let list = try? ModelList.parse(data) else { return nil }
        return model(in: list)
    }

    private static func model(in list: ModelList) -> ModelManifest? {
        list.listedModel(appVersion: RemoteModelList.appVersion,
                         own: ModelFamily.own.compactMap { ModelDiscovery.bundledManifest($0) })
    }

    struct Problem: Error, LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    /// Reads the list at what the user typed and saves both only when it has a model for this app.
    static func add(_ typed: String) async throws {
        let url = try link(typed)
        try await read(url)
        address = url.absoluteString
    }

    /// Reads the saved address again (at start). Without an answer the last good copy stays in use.
    static func refresh() async {
        guard let address, let url = try? link(address) else { return }
        try? await read(url)
    }

    static func remove() {
        address = nil
        try? FileManager.default.removeItem(at: cacheURL)
    }

    private static func read(_ url: URL) async throws {
        let data: Data
        do {
            data = try await RemoteModelList.get(url)
        } catch RemoteModelList.FetchProblem.status(let code) {
            throw Problem(text: code == 404 ? "There is nothing at that address (404)." : "The server answered with error \(code).")
        } catch {
            throw Problem(text: "Could not reach that address. Check it and the connection.")
        }
        guard let list = try? ModelList.parse(data) else {
            throw Problem(text: "There is no valid model list at that address.")
        }
        guard model(in: list) != nil else {
            throw Problem(text: "That list has no extra model this version of the app can run.")
        }
        RemoteModelList.save(data, to: cacheURL)
    }

    private static func link(_ typed: String) throws -> URL {
        #if DEBUG
        if let url = URL(string: typed), url.scheme == "http", url.host == "127.0.0.1" { return url }   // a test server
        #endif
        return try ModelList.address(typed)
    }
}
