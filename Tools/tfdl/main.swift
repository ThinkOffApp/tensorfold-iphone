// tfdl: runs the app's model downloader from a Mac terminal. For testing only; the app does not contain it.
//
//   swift run tfdl --manifest Resources/Models/qwen4.manifest.json --dest /some/empty/dir
//       [--base-url http://127.0.0.1:8000]   another server than huggingface.co
//       [--only-up-to-mb 20]                 leave out files larger than this (a cheap check of the real host)
//       [--segment-mb 128] [--connections 2] [--pretend-free-bytes N]
//
// Run it again after stopping it (ctrl-C, kill -9) and it goes on from what is on disk.
// Exit status: 0 the folder is complete and verified, 2 failed, 3 not enough space, 4 manifest not pinned.
import Foundation
import ModelDownloadCore

func usage() -> Never {
    FileHandle.standardError.write(Data("usage: tfdl --manifest FILE --dest DIR [--base-url URL] [--only-up-to-mb N] [--segment-mb N] [--connections N] [--pretend-free-bytes N]\n".utf8))
    exit(64)
}

var values: [String: String] = [:]
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let key = args.removeFirst()
    guard key.hasPrefix("--"), !args.isEmpty else { usage() }
    values[String(key.dropFirst(2))] = args.removeFirst()
}
guard let manifestPath = values["manifest"], let dest = values["dest"] else { usage() }

var manifest: ModelManifest
do {
    manifest = try ModelManifest.load(from: URL(fileURLWithPath: manifestPath))
} catch {
    print("tfdl: \(error.localizedDescription)")
    exit(2)
}
if let limit = values["only-up-to-mb"].flatMap(Int64.init) {
    manifest.files = manifest.files.filter { $0.size <= limit << 20 }
    manifest.totalBytes = manifest.files.reduce(0) { $0 + $1.size }
    manifest.copies = manifest.copyList.filter { copy in manifest.files.contains { $0.path == copy.from } }
    manifest.folder += "-small-files"
}

var options = ModelDownloader.Options()
if let base = values["base-url"].flatMap(URL.init(string:)) { options.baseURL = base }
if let mb = values["segment-mb"].flatMap(Int64.init) { options.segmentBytes = mb << 20 }
if let n = values["connections"].flatMap(Int.init) { options.connections = n }
if let free = values["pretend-free-bytes"].flatMap(Int64.init) { options.freeBytes = { _ in free } }
options.tasksInFlight = max(2, options.connections + 1)

let destURL = URL(fileURLWithPath: dest, isDirectory: true)
try? FileManager.default.createDirectory(at: destURL, withIntermediateDirectories: true)
let downloader = ModelDownloader(manifest: manifest, documents: destURL, options: options)
var lastLine = 0.0
downloader.onUpdate = { s in
    switch s.phase {
    case .installed:
        print("done: \(downloader.store.finalDir.path) (\(s.fileCount) files, \(PlainFormat.bytes(s.totalBytes)), all verified)")
        exit(0)
    case .failed(let why):
        print("failed: \(why)")
        exit(2)
    default:
        let t = ProcessInfo.processInfo.systemUptime
        guard t - lastLine >= 1 else { return }
        lastLine = t
        let speed = s.bytesPerSecond.map { PlainFormat.bytes(Int64($0)) + "/s" } ?? "-"
        print("\(s.phase) \(PlainFormat.bytes(s.doneBytes)) of \(PlainFormat.bytes(s.totalBytes)), \(s.filesDone)/\(s.fileCount) files, \(speed), \(PlainFormat.timeLeft(s.secondsLeft)), now: \(s.currentFile ?? "-")")
        fflush(stdout)
    }
}
setvbuf(stdout, nil, _IOLBF, 0)
downloader.restoreAndWait()
switch downloader.start(allowCellular: true) {
case .started, .alreadyRunning:
    break
case .alreadyInstalled:
    print("already there: \(downloader.store.finalDir.path); nothing downloaded")
    exit(0)
case .notPinned:
    print("the manifest has no fixed revision (\(manifest.revision)); nothing downloaded")
    exit(4)
case .notEnoughSpace(let needed, let free):
    print("not enough free space: \(PlainFormat.bytes(needed)) needed, \(PlainFormat.bytes(free)) free; nothing downloaded")
    exit(3)
case .failed(let why):
    print("failed: \(why)")
    exit(2)
}
dispatchMain()
