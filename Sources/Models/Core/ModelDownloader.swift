import Foundation

/// Downloads the files of one manifest into `<folder>.partial`, checks each by sha256 and renames the folder
/// when the last one passed.
///
/// How it resumes: every file is asked for in pieces with an HTTP Range header (128 MB by default). A finished
/// piece is moved next to the file and joined to it, so what is on disk always says where to go on. Nothing is
/// kept in memory that a relaunch would need, and URLSession resume data is not used at all. A kill costs at
/// most the pieces that were in flight.
///
/// The session is whatever `Options.sessionConfiguration` makes: a background session in the app, so transfers
/// go on while the app is suspended or gone, and a plain one in the tests and the command line tool. All state
/// lives on one serial queue, which is also the session's delegate queue. Hashing runs on a second queue.
public final class ModelDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    public struct Options {
        public var baseURL = URL(string: "https://huggingface.co")!
        /// Largest piece asked for in one request.
        public var segmentBytes: Int64 = 128 << 20
        /// Transfers at the same time.
        public var connections = 2
        /// Requests handed to the session at a time. Over HTTP/2 a session runs nearly all of them at once, and a
        /// piece is kept only when it is complete, so this also bounds what a cancel throws away (pause, a stall,
        /// the app swiped away): about `tasksInFlight` x `segmentBytes`.
        public var tasksInFlight = Int.max
        /// The same while the app is in the background, where the system wakes it again only once every request
        /// handed over is done. nil: same as `tasksInFlight`.
        public var backgroundTasksInFlight: Int? = nil
        public var marginBytes = SpaceDecision.defaultMargin
        /// Times one file may fail its sha256 check before the download stops.
        public var checksPerFile = 3
        /// Failed requests in a row for one file before the download stops.
        public var failuresInARow = 4
        /// Seconds to wait before asking again after the given number of failures (background sessions only).
        public var retryDelay: (Int) -> TimeInterval = { min(60, pow(2, Double($0))) }
        public var sessionConfiguration: () -> URLSessionConfiguration = { .ephemeral }
        public var freeBytes: (URL) -> Int64? = { ModelStore.freeBytes(at: $0) }
        public var callbackQueue = DispatchQueue.main
        /// Whether `restore` goes on with a download that was running when the app last quit.
        public var continueOnRestore = true
        /// Other models on the phone, whose identical files are taken instead of downloaded.
        public var donors: @Sendable () -> [ModelStore.Donor] = { [] }
        /// While the app is open: seconds with no data at all before the requests in flight are dropped and asked
        /// for again (a stuck connection otherwise waits out the session's resource timeout). 0 turns it off.
        public var stallSeconds: Double = 120

        public init() {}
    }

    public enum Phase: Equatable, Sendable {
        case idle
        case downloading
        /// Nothing is in flight; pieces are being joined and files hashed.
        case checking
        case paused
        case failed(String)
        case installed
    }

    public struct Snapshot: Equatable, Sendable {
        public var phase: Phase = .idle
        public var totalBytes: Int64 = 0
        public var doneBytes: Int64 = 0
        public var fileCount = 0
        public var filesDone = 0
        public var currentFile: String?
        public var currentFileNumber = 0
        public var currentFileBytes: Int64 = 0
        public var currentFileSize: Int64 = 0
        public var bytesPerSecond: Double?
        public var secondsLeft: Double?
        public var secondsWithoutData: Double = 0
        public var allowCellular = false

        public var fraction: Double { totalBytes > 0 ? min(1, Double(doneBytes) / Double(totalBytes)) : 0 }
        public var isBusy: Bool { phase == .downloading || phase == .checking }
    }

    public enum StartResult: Equatable, Sendable {
        case started
        case alreadyRunning
        case alreadyInstalled
        /// The manifest names no fixed revision, so there is nothing safe to download.
        case notPinned
        case notEnoughSpace(needed: Int64, free: Int64)
        case failed(String)
    }

    public let manifest: ModelManifest
    public let store: ModelStore
    /// Called on `Options.callbackQueue`. Set it before the first call to `restore` or `start`.
    public var onUpdate: ((Snapshot) -> Void)?

    private let options: Options
    private let work: DispatchQueue
    private let verifyQueue: DispatchQueue
    private let delegateQueue: OperationQueue

    private enum Mode: Equatable { case idle, active, paused, failed(String), installed }
    private struct Flight {
        let file: Int
        let range: ByteRange
        var received: Int64
    }

    // Everything below is touched on `work` only.
    private var mode: Mode = .idle
    private var allowCellular = false
    private var session: URLSession?
    private var sessionReady = false
    private var flights: [Int: Flight] = [:]
    private var tasks: [Int: URLSessionTask] = [:]
    private var outcomes: [Int: SegmentOutcome] = [:]
    private var verifying = Set<Int>()
    private var checkFailures: [Int: Int] = [:]
    private var requestFailures: [Int: Int] = [:]
    private var wholeFiles = false
    private var generation = 0
    private var dead = false
    private var pumpQueued = false
    private var settled: (total: Int64, perFile: [Int64]) = (0, [])
    private var verifiedCount = 0
    private var rate = RateEstimator()
    private var lastDataAt = 0.0
    private var lastPublish = 0.0
    private var ticker: DispatchSourceTimer?
    private var backgroundCompletions: [() -> Void] = []
    private var lastTick = 0.0
    private var inBackground = false

    private let lock = NSLock()
    private var lockedSnapshot = Snapshot()
    private var lockedGeneration = 0

    public init(manifest: ModelManifest, documents: URL, options: Options = Options()) {
        self.manifest = manifest
        self.store = ModelStore(manifest: manifest, documents: documents)
        self.options = options
        self.work = DispatchQueue(label: "tensorfold.download." + manifest.family, qos: .utility)
        self.verifyQueue = DispatchQueue(label: "tensorfold.download.verify." + manifest.family, qos: .utility)
        self.delegateQueue = OperationQueue()
        super.init()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = work
        var first = Snapshot()
        first.totalBytes = manifest.totalBytes
        first.fileCount = manifest.files.count
        lockedSnapshot = first
    }

    /// The latest state, readable from any thread.
    public var snapshot: Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return lockedSnapshot
    }

    /// Whether the model would fit right now. Safe from any thread.
    public func spaceDecision() -> SpaceDecision {
        let present = store.bytesPresent()
        return SpaceDecision.decide(bytesOnDisk: manifest.bytesOnDisk, alreadyThere: present.total + sharedBytes(present.perFile),
                                    margin: options.marginBytes, free: options.freeBytes(store.documents))
    }

    /// Bytes a start would not download: what is here already, and files another model on the phone has.
    public func sharedBytes() -> Int64 {
        let present = store.bytesPresent()
        return present.total + sharedBytes(present.perFile)
    }

    private func sharedBytes(_ present: [Int64]) -> Int64 {
        store.shared(with: options.donors()).keys.reduce(0) { $0 + manifest.files[$1].size - present[$1] }
    }

    // MARK: Commands

    /// Looks at the disk and takes up where the last launch stopped. Call once after creating the object.
    public func restore() {
        work.async { self.restoreOnQueue() }
    }

    /// Like `restore`, but returns when the disk has been read.
    public func restoreAndWait() {
        work.sync { self.restoreOnQueue() }
    }

    /// Starts a new download, or goes on with a paused one. Nothing is requested when the model is already there,
    /// when it does not fit, or when the manifest is not pinned.
    @discardableResult
    public func start(allowCellular: Bool) -> StartResult {
        work.sync { () -> StartResult in
            guard !dead else { return .failed("stopped") }
            if store.finalComplete {
                mode = .installed
                publish(force: true)
                return .alreadyInstalled
            }
            if mode == .active { return .alreadyRunning }
            guard manifest.isPinned else { return .notPinned }
            if store.finalExists {
                // An older or cut-short model folder: it stays as it is, and only what it lacks is downloaded.
                do { try store.vouchForGoodFiles() } catch {
                    return .failed("Could not reuse the incomplete model folder: \(error.localizedDescription)")
                }
                if store.finalComplete {
                    store.deletePartial()
                    mode = .installed
                    publish(force: true)
                    return .alreadyInstalled
                }
            }
            self.allowCellular = allowCellular
            return beginOnQueue()
        }
    }

    public func pause() {
        work.async {
            guard self.mode == .active else { return }
            self.mode = .paused
            self.persist(paused: true, message: nil)
            self.cancelTasks()
            self.rate.reset()
            self.publish(force: true)
        }
    }

    /// Goes on after a pause or a failure.
    @discardableResult
    public func resume() -> StartResult {
        work.sync { () -> StartResult in
            guard !dead else { return .failed("stopped") }
            switch mode {
            case .active: return .alreadyRunning
            case .installed: return .alreadyInstalled
            case .idle: return .failed("nothing to resume")
            case .paused, .failed: return beginOnQueue()
            }
        }
    }

    /// Stops and deletes everything downloaded so far.
    public func cancel() {
        work.sync {
            guard mode != .installed else { return }
            bumpGeneration()
            mode = .idle
            cancelTasks()
            verifying.removeAll()
            store.deletePartial()
            settled = (0, [])
            verifiedCount = 0
            publish(force: true)
        }
    }

    /// Deletes the finished model folder, and an update of it that has not ended.
    public func deleteInstalled() throws {
        try work.sync {
            if mode != .installed {
                bumpGeneration()
                mode = .idle
                cancelTasks()
                verifying.removeAll()
            }
            store.deletePartial()
            try store.deleteFinal()
            mode = .idle
            settled = (0, [])
            verifiedCount = 0
            publish(force: true)
        }
    }

    /// Changes whether mobile data may be used. Requests in flight are asked again under the new rule.
    public func setAllowCellular(_ allowed: Bool) {
        work.async {
            guard self.allowCellular != allowed else { return }
            self.allowCellular = allowed
            if self.store.partialExists {
                self.persist(paused: self.mode != .active, message: self.failureMessage)
            }
            if self.mode == .active { self.cancelTasks() }
            self.publish(force: true)
        }
    }

    /// Requests handed to the session right now (for tests).
    var inFlightCount: Int { work.sync { flights.count } }

    /// Tells whether the app is in the background, which picks how many requests are handed over at a time.
    /// Coming back to the foreground cancels nothing: the larger background batch runs out and is not topped up.
    /// `done` runs on the downloader's queue once any new requests are with the session.
    public func setInBackground(_ background: Bool, done: (() -> Void)? = nil) {
        work.async {
            self.inBackground = background
            self.pump()
            done?()
        }
    }

    /// For `application(_:handleEventsForBackgroundURLSession:completionHandler:)`: connects to the session so its
    /// finished transfers are delivered, and calls `completion` on the main queue when the system says all are in.
    public func handleBackgroundEvents(completion: @escaping () -> Void) {
        work.async {
            self.backgroundCompletions.append(completion)
            self.attach()
        }
    }

    /// Drops the session and ignores everything from now on. The files stay as they are. For tests and tools: it
    /// is what a kill looks like from the disk's point of view.
    public func shutdown() {
        work.sync {
            dead = true
            bumpGeneration()
            ticker?.cancel()
            ticker = nil
            session?.invalidateAndCancel()
            session = nil
        }
    }

    // MARK: State machine (on `work`)

    private var failureMessage: String? {
        if case .failed(let why) = mode { return why }
        return nil
    }

    private func restoreOnQueue() {
        guard !dead else { return }
        defer { publish(force: true) }
        if store.finalComplete {
            // Closed between the end of an update and its clean-up.
            store.deletePartial()
            mode = .installed
            return
        }
        guard store.partialExists else {
            mode = .idle
            return
        }
        let state = store.readState()
        guard let state, state.revision == manifest.revision else {
            mode = .idle
            // Left by another version of the manifest, or cut off before the first request: start clean. Without a
            // state it can hold the installed model's files, which are never deleted; one that cannot be read (the
            // phone is locked since it was switched on) says nothing, and Download goes on with what is there.
            if state == nil {
                if store.stateExists { return }
                do { try store.putBackFiles() } catch { return }
                if store.finalComplete { mode = .installed }
            }
            store.deletePartial()
            return
        }
        allowCellular = state.allowCellular
        refreshSettled()
        if state.paused {
            mode = state.message.map { .failed($0) } ?? .paused
        } else if options.continueOnRestore {
            mode = .active
            startTicker()
            attach()
        } else {
            mode = .paused
        }
    }

    private func beginOnQueue() -> StartResult {
        let space = spaceDecision()
        if case .tooSmall(let needed, let free) = space {
            return .notEnoughSpace(needed: needed, free: free)
        }
        do {
            try store.preparePartial()
            try store.writeState(DownloadState(revision: manifest.revision, allowCellular: allowCellular, paused: false))
        } catch {
            return .failed("Could not write to the app's storage: \(error.localizedDescription)")
        }
        store.takeShared(store.shared(with: options.donors()))
        checkFailures.removeAll()
        requestFailures.removeAll()
        rate.reset()
        lastDataAt = now()
        mode = .active
        refreshSettled()
        startTicker()
        attach()
        publish(force: true)
        return .started
    }

    private func persist(paused: Bool, message: String?) {
        try? store.writeState(DownloadState(revision: manifest.revision, allowCellular: allowCellular,
                                            paused: paused, message: message))
    }

    private func fail(_ message: String) {
        guard mode == .active else { return }
        mode = .failed(message)
        persist(paused: true, message: message)
        // Requests still running are left to finish: their pieces are kept, so Try again starts from them.
        publish(force: true)
    }

    private func bumpGeneration() {
        generation += 1
        lock.lock()
        lockedGeneration = generation
        lock.unlock()
    }

    private func isCurrent(_ generation: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return lockedGeneration == generation
    }

    private func now() -> Double { ProcessInfo.processInfo.systemUptime }

    private func startTicker() {
        guard ticker == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: work)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if self.mode == .active {
                self.checkStall()
                self.publish()
            } else {
                self.ticker?.cancel()
                self.ticker = nil
            }
        }
        ticker = timer
        timer.resume()
    }

    /// Drops and re-asks the requests in flight when none has delivered data for `stallSeconds`. Only while the app
    /// runs: a tick that comes long after the last one means the app was suspended, and the clock starts again.
    private func checkStall() {
        let time = now()
        defer { lastTick = time }
        if lastTick > 0, time - lastTick > 5 { lastDataAt = time; return }
        guard options.stallSeconds > 0, sessionReady, !flights.isEmpty, time - lastDataAt > options.stallSeconds else { return }
        lastDataAt = time
        cancelTasks()
    }

    // MARK: Session

    private func attach() {
        guard !dead else { return }
        if session != nil {
            if sessionReady { schedulePump() }
            return
        }
        let config = options.sessionConfiguration()
        config.httpMaximumConnectionsPerHost = max(1, options.connections)
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let made = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
        session = made
        sessionReady = false
        made.getAllTasks { [weak self] found in
            self?.work.async {
                guard let self, !self.dead, self.session === made else { return }
                // Transfers that outlived the last launch. Running ones are kept, anything else is dropped. A build
                // before 0.4.5 handed over every piece at once: of those, the ones that have received data are kept
                // (cancelling them loses it) and the ones that report no bytes yet only up to the current window.
                // Cancelling those loses at most what arrived since the session's last progress count.
                let window = self.inBackground ? (self.options.backgroundTasksInFlight ?? self.options.tasksInFlight)
                                               : self.options.tasksInFlight
                var unstartedRoom = max(0, window - found.filter { $0.countOfBytesReceived > 0 }.count)
                for task in found.sorted(by: { $0.countOfBytesReceived > $1.countOfBytesReceived }) {
                    if self.mode == .active, task.countOfBytesReceived == 0,
                       task.state == .running || task.state == .suspended, self.flights[task.taskIdentifier] == nil {
                        if unstartedRoom == 0 {
                            task.cancel()
                            continue
                        }
                        unstartedRoom -= 1
                    }
                    if self.mode == .active, task.state == .running || task.state == .suspended,
                       let (file, range) = self.parse(task.taskDescription), self.flights[task.taskIdentifier] == nil {
                        self.flights[task.taskIdentifier] = Flight(file: file, range: range, received: task.countOfBytesReceived)
                        self.tasks[task.taskIdentifier] = task
                        if task.state == .suspended { task.resume() }
                    } else if task.state == .running || task.state == .suspended, self.flights[task.taskIdentifier] == nil {
                        task.cancel()
                    }
                }
                self.sessionReady = true
                self.schedulePump()
            }
        }
    }

    private func cancelTasks() {
        for task in tasks.values { task.cancel() }
    }

    private func describe(_ file: Int, _ range: ByteRange) -> String {
        "tfdl1|\(manifest.revision.prefix(12))|\(file)|\(range.offset)|\(range.length)"
    }

    private func parse(_ description: String?) -> (Int, ByteRange)? {
        guard let parts = description?.split(separator: "|"), parts.count == 5, parts[0] == "tfdl1",
              parts[1] == manifest.revision.prefix(12), let file = Int(parts[2]), let offset = Int64(parts[3]),
              let length = Int64(parts[4]), manifest.files.indices.contains(file), offset >= 0, length > 0,
              length <= manifest.files[file].size, offset <= manifest.files[file].size - length else { return nil }
        return (file, ByteRange(offset: offset, length: length))
    }

    private func schedulePump() {
        guard !pumpQueued else { return }
        pumpQueued = true
        work.async {
            self.pumpQueued = false
            self.pump()
        }
    }

    /// Looks at what is on disk and in flight, joins what can be joined, starts the checks that are due and asks
    /// for what is still missing. Called after every event; doing it twice changes nothing.
    private func pump() {
        guard mode == .active, sessionReady, !dead, let session else { return }
        do {
            let loose = store.segmentsOnDisk(), here = store.filesHere()
            var again = false
            var allVerified = true
            let window = inBackground ? (options.backgroundTasksInFlight ?? options.tasksInFlight) : options.tasksInFlight
            var room = window - flights.count
            for index in manifest.files.indices {
                if here.contains(index) { continue }
                allVerified = false
                if verifying.contains(index) { continue }
                let file = manifest.files[index]
                let pieces = loose[index] ?? []
                if file.size == 0 {
                    try store.createEmptyPart(index)
                    beginCheck(index)
                    continue
                }
                if !pieces.isEmpty || store.partSize(index) > file.size {
                    if try store.joinNext(index, pieces: pieces) {
                        again = true
                        continue
                    }
                }
                let have = store.partSize(index)
                let flying = flights.filter { $0.value.file == index }
                if have == file.size {
                    for id in flying.keys { tasks[id]?.cancel() }
                    if flying.isEmpty { beginCheck(index) }
                    continue
                }
                guard room > 0 else { continue }
                let step = wholeFiles ? file.size : options.segmentBytes
                let held = pieces + flying.values.map(\.range)
                for range in SegmentPlanner.missing(fileSize: file.size, partSize: have, held: held, segmentBytes: step) {
                    guard room > 0 else { break }
                    request(index, range, on: session)
                    room -= 1
                }
            }
            if allVerified {
                if store.finalExists { try store.merge() } else { try store.promote() }
                mode = .installed
                cancelTasks()
            } else if again {
                schedulePump()
            }
            refreshSettled()
            publish(force: allVerified)
        } catch {
            fail("Could not save the download: \(error.localizedDescription)")
        }
    }

    private func request(_ index: Int, _ range: ByteRange, on session: URLSession) {
        let file = manifest.files[index]
        var request = URLRequest(url: manifest.url(for: file, base: options.baseURL))
        request.setValue(range.httpRange, forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.allowsCellularAccess = allowCellular
        request.allowsExpensiveNetworkAccess = allowCellular
        let task = session.downloadTask(with: request)
        task.taskDescription = describe(index, range)
        task.countOfBytesClientExpectsToSend = 1024
        task.countOfBytesClientExpectsToReceive = range.length + 4096
        let failures = requestFailures[index] ?? 0
        if failures > 0 {
            let delay = options.retryDelay(failures)
            if delay > 0 { task.earliestBeginDate = Date().addingTimeInterval(delay) }
        }
        flights[task.taskIdentifier] = Flight(file: index, range: range, received: 0)
        tasks[task.taskIdentifier] = task
        task.resume()
    }

    private func beginCheck(_ index: Int) {
        verifying.insert(index)
        let generation = self.generation
        let url = store.partURL(index)
        verifyQueue.async { [weak self] in
            let result = Result { try FileHasher.sha256Hex(of: url) { self?.isCurrent(generation) != true } }
            self?.work.async { self?.checked(index, generation, result) }
        }
    }

    private func checked(_ index: Int, _ generation: Int, _ result: Result<String?, Error>) {
        guard generation == self.generation, !dead else { return }
        verifying.remove(index)
        let file = manifest.files[index]
        switch result {
        case .success(let hex?) where hex == file.sha256 && store.partSize(index) == file.size:
            do {
                try store.markVerified(index)
            } catch {
                fail("Could not save the download: \(error.localizedDescription)")
                return
            }
        case .success(.none):
            return
        default:
            // Wrong bytes, wrong size or unreadable: throw the file away and fetch it again.
            store.resetFile(index)
            checkFailures[index, default: 0] += 1
            if checkFailures[index]! >= options.checksPerFile {
                refreshSettled()
                fail("\(file.path) arrived damaged \(options.checksPerFile) times. Try again later.")
                return
            }
        }
        schedulePump()
    }

    // MARK: URLSession delegate (delivered on `work`)

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                           totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard !dead, flights[downloadTask.taskIdentifier] != nil else { return }
        flights[downloadTask.taskIdentifier]?.received = totalBytesWritten
        lastDataAt = now()
        publish()
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The body must be moved before this method returns; the system deletes it afterwards.
        guard !dead, mode != .idle, mode != .installed, let (index, range) = parse(downloadTask.taskDescription),
              store.partialExists, !store.isVerified(index), !verifying.contains(index) else { return }
        let id = downloadTask.taskIdentifier
        let file = manifest.files[index]
        let http = downloadTask.response as? HTTPURLResponse
        var outcome = SegmentOutcome.decide(status: http?.statusCode ?? 0,
                                            contentRange: http?.value(forHTTPHeaderField: "Content-Range"),
                                            bodyBytes: ModelStore.size(of: location) ?? -1,
                                            requested: range, fileSize: file.size)
        do {
            switch outcome {
            case .segment(let got):
                try store.keepSegment(from: location, index: index, range: got)
                requestFailures[index] = 0
            case .wholeFile:
                for (other, flight) in flights where flight.file == index && other != id { tasks[other]?.cancel() }
                try store.keepWholeFile(from: location, index: index)
                requestFailures[index] = 0
                if range.length < file.size, !wholeFiles {
                    // The server ignored the Range header. Every further piece would be a whole file again, so
                    // ask for whole files from here on and drop the requests that started past the beginning.
                    wholeFiles = true
                    for (other, flight) in flights where flight.range.offset > 0 && other != id { tasks[other]?.cancel() }
                }
            case .retry, .fatal:
                break
            }
        } catch {
            outcome = .fatal("the file could not be saved (\(error.localizedDescription))")
        }
        outcomes[id] = outcome
        lastDataAt = now()
        // The body now counts as bytes on disk, no longer as bytes in flight.
        flights[id]?.received = 0
        refreshSettled()
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !dead else { return }
        let id = task.taskIdentifier
        flights[id] = nil
        tasks[id] = nil
        let outcome = outcomes.removeValue(forKey: id)
        guard mode == .active, let (index, _) = parse(task.taskDescription) else { return }
        if let error = error as NSError? {
            if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled {
                schedulePump()
            } else {
                requestFailed(index, error.localizedDescription)
            }
            return
        }
        switch outcome {
        case .fatal(let why): fail("The download stopped: \(why).")
        case .retry(let why): requestFailed(index, why)
        case .segment, .wholeFile, nil: schedulePump()
        }
    }

    private func requestFailed(_ index: Int, _ why: String) {
        requestFailures[index, default: 0] += 1
        if requestFailures[index]! >= options.failuresInARow {
            let text = why.hasSuffix(".") ? String(why.dropLast()) : why
            fail("The download stopped: \(text).")
        } else {
            schedulePump()
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // Keep asking for the same piece after a redirect (the file host hands large files to another server).
        var next = request
        if next.value(forHTTPHeaderField: "Range") == nil,
           let range = task.originalRequest?.value(forHTTPHeaderField: "Range") {
            next.setValue(range, forHTTPHeaderField: "Range")
        }
        completionHandler(next)
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let done = backgroundCompletions
        backgroundCompletions = []
        for handler in done { DispatchQueue.main.async(execute: handler) }
    }

    public func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
        if self.session === session {
            self.session = nil
            sessionReady = false
        }
    }

    // MARK: Progress

    private func refreshSettled() {
        guard store.partialExists else {
            settled = (mode == .installed ? manifest.totalBytes : 0, [])
            verifiedCount = mode == .installed ? manifest.files.count : 0
            return
        }
        settled = store.bytesPresent()
        verifiedCount = store.filesHere().count
    }

    private func publish(force: Bool = false) {
        let time = now()
        guard force || time - lastPublish >= 0.2 else { return }
        lastPublish = time
        var s = Snapshot()
        s.totalBytes = manifest.totalBytes
        s.fileCount = manifest.files.count
        s.allowCellular = allowCellular
        switch mode {
        case .idle: s.phase = .idle
        case .paused: s.phase = .paused
        case .failed(let why): s.phase = .failed(why)
        case .installed: s.phase = .installed
        case .active: s.phase = flights.isEmpty && sessionReady ? .checking : .downloading
        }
        if mode == .installed {
            s.doneBytes = s.totalBytes
            s.filesDone = s.fileCount
        } else {
            var perFile = settled.perFile.count == manifest.files.count
                ? settled.perFile : [Int64](repeating: 0, count: manifest.files.count)
            if mode == .active {
                for flight in flights.values {
                    perFile[flight.file] = min(manifest.files[flight.file].size,
                                               perFile[flight.file] + min(flight.received, flight.range.length))
                }
            }
            s.doneBytes = min(s.totalBytes, perFile.reduce(0, +))
            s.filesDone = verifiedCount
            if mode != .idle, let current = manifest.files.indices.first(where: { perFile[$0] < manifest.files[$0].size })
                ?? verifying.min() {
                s.currentFile = manifest.files[current].path
                s.currentFileNumber = current + 1
                s.currentFileBytes = perFile[current]
                s.currentFileSize = manifest.files[current].size
            }
            if mode == .active {
                rate.add(bytes: s.doneBytes, at: time)
                s.bytesPerSecond = rate.bytesPerSecond
                s.secondsLeft = rate.secondsLeft(remaining: s.totalBytes - s.doneBytes)
                s.secondsWithoutData = max(0, time - lastDataAt)
            }
        }
        lock.lock()
        lockedSnapshot = s
        lock.unlock()
        if let onUpdate {
            options.callbackQueue.async { onUpdate(s) }
        }
    }
}
