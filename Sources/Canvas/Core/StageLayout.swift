import CoreGraphics

/// The stage and the live chat share the entire window. The chat already renders streamed code.
enum StageLayout: String {
    case folded, half, open

    static func automatic(regular: Bool, hasInnerDisplay: Bool, division: CGRect?) -> StageLayout {
        if let division, !division.isEmpty { return .half }
        return regular || hasInnerDisplay ? .open : .folded
    }
}

/// The person's own split between the face and the chat; nil follows the fold. Each one must change what is on the
/// screen (23 Dec 2026: "the auto / face only / half fold / open selector does not work": the choices were
/// 46 and 50 percent, or a code window that was empty).
enum StagePick: String, CaseIterable {
    case big, half, small

    /// The face's part of the window.
    var share: CGFloat {
        switch self {
        case .big: return 0.76
        case .half: return 0.5
        case .small: return 0.24
        }
    }

    /// A double tap on the face goes round: big, half, small, and back to following the fold.
    static func after(_ pick: StagePick?) -> StagePick? {
        switch pick {
        case nil: return .big
        case .big: return .half
        case .half: return .small
        case .small: return nil
        }
    }
}

/// Partition the available content at the system's actual division, allowing for toolbars,
/// safe areas and a keyboard. A horizontal crease puts the stage above the conversation.
/// A vertical crease keeps chat on the leading side and the stage on the trailing side.
struct CanvasPartition: Equatable {
    let sideBySide: Bool
    let first: CGFloat
    let gap: CGFloat

    init(size: CGSize, division: CGRect?, pick: StagePick? = nil) {
        let bounds = CGRect(origin: .zero, size: size)
        // Half and half is what the crease does already; a big or a small face goes across it, as asked.
        if pick == nil || pick == .half, let rect = division?.intersection(bounds), !rect.isEmpty {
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
        sideBySide = size.width > size.height
        gap = 1
        let span = sideBySide ? size.width : size.height
        // Side by side the chat comes first, stacked the face does.
        let face = pick?.share ?? (sideBySide ? 0.58 : 0.46)
        let wanted = (span * (sideBySide ? 1 - face : face)).rounded()
        // The message box and the last lines always fit, also with the keyboard up.
        let chat: CGFloat = sideBySide ? 300 : 220
        let fits = pick != .big ? wanted : sideBySide ? max(wanted, min(chat, span / 2)) : min(wanted, max(span - chat, span / 2))
        first = max(0, min(span - gap, fits.rounded()))
    }
}
