import Foundation

/// The size a picture gets before the model sees it. The whole picture stays in view: a tall screenshot used to lose
/// its top and bottom, because every picture was cut to 3:4 (a reviewer, 24 Dec 2026).
public enum PhotoGrid {
    /// Pixels a side of one visual token.
    public static let block = 32

    /// Width and height in pixels, multiples of `block`, closest to the picture's own shape within `tokens` blocks.
    public static func size(width: Double, height: Double, tokens: Int) -> (width: Int, height: Int) {
        let shape = max(1, width) / max(1, height)
        var best = (columns: 2, rows: 2), least = Double.infinity
        for columns in 2...max(2, tokens / 2) {
            let rows = min(tokens / columns, max(2, Int((Double(columns) / shape).rounded())))
            guard rows >= 2 else { continue }
            // A small stretch is allowed when it uses many more of the tokens.
            let stretch = abs(log(Double(columns) / Double(rows) / shape))
            let cost = stretch + 0.5 * (1 - Double(columns * rows) / Double(tokens))
            if cost < least { (best, least) = ((columns, rows), cost) }
        }
        return (best.columns * block, best.rows * block)
    }
}
