import Foundation

/// The Christmas edition (23 Dec 2026: the lobster wears an elf hat): on by this phone's date, gone by itself.
/// Resources/stage.html has the same dates for the lobster's face.
public enum Christmas {
    public static let key = "tf.christmas"

    /// 1 to 30 December (23 Dec 2026).
    public static func season(_ date: Date = Date(), calendar: Calendar = Calendar(identifier: .gregorian)) -> Bool {
        let d = calendar.dateComponents([.month, .day], from: date)
        return d.month == 12 && (d.day ?? 31) <= 30
    }
}
