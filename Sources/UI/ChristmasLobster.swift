import SwiftUI

/// The lobster in its elf hat on an empty chat, during the season. It rocks when it appears and when it is tapped.
struct ChristmasLobster: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var taps = 0
    private static let picture: UIImage? = {
        guard let url = Bundle.main.url(forResource: "christmas-lobster", withExtension: "png") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }()

    var body: some View {
        if let picture = Self.picture {
            HStack(spacing: 14) {
                Image(uiImage: picture).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(height: 90)
                    .background(Circle().fill(TFTheme.magenta.opacity(0.22)).blur(radius: 24))
                    .keyframeAnimator(initialValue: 0.0, trigger: taps) { view, angle in
                        view.rotationEffect(.degrees(angle), anchor: .bottom)
                    } keyframes: { _ in
                        KeyframeTrack {
                            CubicKeyframe(7, duration: 0.22); CubicKeyframe(-7, duration: 0.3)
                            CubicKeyframe(5, duration: 0.3); CubicKeyframe(-3, duration: 0.28); CubicKeyframe(0, duration: 0.25)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { if !still { taps += 1 } }
                Text("Merry\nChristmas!").font(.title2.weight(.bold)).foregroundStyle(TFTheme.hotpink)
            }
            .onAppear { if !still { taps += 1 } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Merry Christmas from the lobster in an elf hat")
        }
    }
}
