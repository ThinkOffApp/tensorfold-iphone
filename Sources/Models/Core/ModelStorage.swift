import Foundation

/// What the models on the phone take, and the question asked once a new one is ready while others are still there
/// (24 Dec 2026: old models should not pile up). Nothing is ever deleted without the person's own tap: a
/// wrong guess could cost a 47 GB download.
public enum ModelStorage {
    public struct Item: Equatable, Sendable {
        public let name: String
        public let bytes: Int64
        public init(name: String, bytes: Int64) { self.name = name; self.bytes = bytes }
    }

    /// Bytes of every file in the folder, with what the app itself wrote there (the 2-bit file, for one).
    public static func folderBytes(_ dir: URL) -> Int64 {
        guard let all = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var sum: Int64 = 0
        for case let url as URL in all {
            guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true else { continue }
            sum += Int64(v.fileSize ?? 0)
        }
        return sum
    }

    /// "Two models take 57.3 GB. 80.0 GB is free."
    public static func summary(_ items: [Item], free: Int64?) -> String {
        let used: String
        switch items.count {
        case 0: used = "No model is here yet."
        case 1: used = "One model takes \(PlainFormat.bytes(items[0].bytes))."
        default: used = "\(items.count) models take \(PlainFormat.bytes(items.reduce(0) { $0 + $1.bytes }))."
        }
        guard let free else { return used }
        return used + " \(PlainFormat.bytes(free)) is free."
    }

    /// The text of the question after a download, or nil when no other model is on the phone.
    public static func question(others: [Item]) -> String? {
        guard !others.isEmpty else { return nil }
        let list = others.sorted { $0.bytes > $1.bytes }.map { "\($0.name) (\(PlainFormat.bytes($0.bytes)))" }
        let names = list.count == 1 ? list[0] : list.dropLast().joined(separator: ", ") + " and " + list[list.count - 1]
        return "You also have \(names). Keep \(list.count == 1 ? "it" : "them"), or delete what you no longer use?"
    }
}
