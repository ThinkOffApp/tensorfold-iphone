import CoreGraphics

/// The stage and the live chat share the entire window. The chat already renders streamed code.
enum StageLayout: String {
    case folded, half, open

    var next: StageLayout {
        switch self {
        case .folded: return .half
        case .half: return .open
        case .open: return .folded
        }
    }

    static func automatic(regular: Bool, hasInnerDisplay: Bool, division: CGRect?) -> StageLayout {
        if let division, !division.isEmpty { return .half }
        return regular || hasInnerDisplay ? .open : .folded
    }
}

/// Partition the available content at the system's actual division, allowing for toolbars,
/// safe areas and a keyboard. A horizontal crease puts the stage above the conversation.
/// A vertical crease keeps chat on the leading side and the stage on the trailing side.
struct CanvasPartition: Equatable {
    let sideBySide: Bool
    let first: CGFloat
    let gap: CGFloat

    init(size: CGSize, division: CGRect?, manualHalf: Bool) {
        let bounds = CGRect(origin: .zero, size: size)
        if let rect = division?.intersection(bounds), !rect.isEmpty {
            let vertical = rect.height > rect.width
            let before = vertical ? rect.minX : rect.minY
            let after = vertical ? size.width - rect.maxX : size.height - rect.maxY
            if before > 0 && after > 0 {
                sideBySide = vertical
                first = before
                gap = vertical ? rect.width : rect.height
                return
            }
        }
        sideBySide = !manualHalf && size.width > size.height
        gap = 1
        let span = sideBySide ? size.width : size.height
        let fraction = manualHalf ? 0.50 : (sideBySide ? 0.42 : 0.46)
        first = max(0, min(span - gap, (span * fraction).rounded()))
    }
}
