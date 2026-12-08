import SwiftUI
import UIKit

enum TFTheme {
    static let bg = Color(red: 0.031, green: 0.031, blue: 0.047)            // #08080c
    static let surface = Color(red: 0.082, green: 0.082, blue: 0.118)       // #15151e
    static let surfaceRaised = Color(red: 0.118, green: 0.118, blue: 0.169) // #1e1e2b
    static let border = Color.white.opacity(0.09)
    static let magenta = Color(red: 1.0, green: 0.0, blue: 1.0)             // #ff00ff
    static let hotpink = Color(red: 1.0, green: 0.412, blue: 0.706)         // #ff69b4
    static let lavender = Color(red: 0.902, green: 0.722, blue: 1.0)        // #e6b8ff
    static let deepMagenta = Color(red: 0.780, green: 0.082, blue: 0.522)   // #c71585
    static let textSoft = Color(red: 0.824, green: 0.816, blue: 0.863)      // #d2d0dc
    static let textMuted = Color(red: 0.596, green: 0.580, blue: 0.659)     // #9894a8
    static let textDim = Color(red: 0.396, green: 0.380, blue: 0.471)       // #656178

    static let accentGradient = LinearGradient(
        colors: [Color(red: 1.0, green: 0.467, blue: 0.784), magenta, Color(red: 0.847, green: 0.588, blue: 1.0)],
        startPoint: .leading, endPoint: .trailing
    )
    static let userBubbleGradient = LinearGradient(
        colors: [deepMagenta, Color(red: 0.486, green: 0.157, blue: 0.725)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
}

struct TensorFoldLogoIcon: View {
    let size: CGFloat
    private static let cachedImage: UIImage? = {
        guard let url = Bundle.main.url(forResource: "tensorfold-logo", withExtension: "png") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }()

    var body: some View {
        if let uiImage = Self.cachedImage {
            Image(uiImage: uiImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "sparkles")
                .font(.system(size: size * 0.85))
                .foregroundStyle(TFTheme.accentGradient)
                .frame(width: size, height: size)
        }
    }
}

struct ThinkOffHeartIcon: View {
    let size: CGFloat
    private static let cachedImage: UIImage? = {
        guard let url = Bundle.main.url(forResource: "thinkoff-heart", withExtension: "png") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }()

    var body: some View {
        if let uiImage = Self.cachedImage {
            Image(uiImage: uiImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "heart.fill")
                .font(.system(size: size * 0.85))
                .foregroundStyle(TFTheme.accentGradient)
                .frame(width: size, height: size)
        }
    }
}
