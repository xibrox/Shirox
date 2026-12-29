import SwiftUI

/// Two colours taken from a poster: a dark one its text sits on, and a bright one for the button.
struct ArtworkTint: Equatable {
    var shadeHSB: SIMD3<Double>
    var accentHSB: SIMD3<Double>

    static let neutral = ArtworkTint(shadeHSB: [0, 0, 0.08], accentHSB: [0, 0, 1])

    var shade: Color { Color(hue: shadeHSB.x, saturation: shadeHSB.y, brightness: shadeHSB.z) }
    /// The colour picked in Settings; without one, the artwork's.
    var accent: Color {
        AppTint.current.color ?? Color(hue: accentHSB.x, saturation: accentHSB.y, brightness: accentHSB.z)
    }
    /// What's written on `accent`.
    var onAccent: Color {
        switch AppTint.current {
        case .monochrome: return shade
        case .orange, .green: return .black
        case .blue, .purple, .pink, .brown: return .white
        }
    }

    init(shadeHSB: SIMD3<Double>, accentHSB: SIMD3<Double>) {
        self.shadeHSB = shadeHSB
        self.accentHSB = accentHSB
    }

    init?(image: PlatformImage) {
        #if os(macOS)
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        #else
        guard let cgImage = image.cgImage else { return nil }
        #endif
        self.init(cgImage: cgImage)
    }

    /// Reads the image shrunk to a few pixels: the average of its lower third gives the dark
    /// colour, its strongest colour the bright one.
    init?(cgImage: CGImage) {
        let width = 8, height = 12
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        // Typed step by step: Xcode 26 gives up on these as single expressions.
        let colours: [SIMD3<Double>] = stride(from: 0, to: pixels.count, by: 4).map { (index: Int) -> SIMD3<Double> in
            let red = Double(pixels[index]), green = Double(pixels[index + 1]), blue = Double(pixels[index + 2])
            return SIMD3<Double>(red, green, blue) / 255.0
        }
        let lower = colours.suffix(width * height / 3)
        let sum: SIMD3<Double> = lower.reduce(SIMD3<Double>.zero, +)
        let base: SIMD3<Double> = Self.hsb(sum / Double(lower.count))
        shadeHSB = [base.x, min(base.y * 1.2, 0.75), 0.2]
        let strength = { (hsb: SIMD3<Double>) -> Double in hsb.y * hsb.z }
        let strongest: SIMD3<Double> = colours.map(Self.hsb).max { strength($0) < strength($1) } ?? base
        // Pale enough that the dark symbol on it stays readable whatever the hue.
        accentHSB = strength(strongest) < 0.12 ? [0, 0, 1] : [strongest.x, min(strongest.y, 0.5), 1]
    }

    private static func hsb(_ rgb: SIMD3<Double>) -> SIMD3<Double> {
        let high = rgb.max(), low = rgb.min(), range = high - low
        guard range > 0 else { return [0, 0, high] }
        let sector: Double
        if high == rgb.x {
            sector = (rgb.y - rgb.z) / range
        } else if high == rgb.y {
            sector = 2 + (rgb.z - rgb.x) / range
        } else {
            sector = 4 + (rgb.x - rgb.y) / range
        }
        return [(sector < 0 ? sector + 6 : sector) / 6, range / high, high]
    }
}

private struct ArtworkTintKey: EnvironmentKey {
    static let defaultValue: ArtworkTint? = nil
}

extension EnvironmentValues {
    /// Set inside a full-screen page: its artwork's colours. nil on every other page.
    var artworkTint: ArtworkTint? {
        get { self[ArtworkTintKey.self] }
        set { self[ArtworkTintKey.self] = newValue }
    }
}

extension View {
    /// A detail page's main button, Watch or Read: filled with the artwork's colour on a
    /// full-screen page, white on the cinematic one, frosted on the others.
    func watchCapsule(cinematic: Bool = false) -> some View {
        modifier(WatchCapsule(cinematic: cinematic))
    }
}

private struct WatchCapsule: ViewModifier {
    let cinematic: Bool
    @Environment(\.artworkTint) private var tint
    @Environment(\.cinematicRows) private var isOnCinematicPage

    private var isWhite: Bool { cinematic || isOnCinematicPage }

    private var fill: AnyShapeStyle {
        if let tint { return AnyShapeStyle(tint.accent) }
        return isWhite ? AnyShapeStyle(Color.white) : AnyShapeStyle(.ultraThinMaterial)
    }

    func body(content: Content) -> some View {
        content
            .frame(height: tint == nil ? 46 : 50)
            .background(fill, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(isWhite || tint != nil ? 0 : 0.15), lineWidth: 1))
            .foregroundStyle(tint?.onAccent ?? (isWhite ? Color.black : Color.primary))
            .contentShape(Capsule())
    }
}
