import SwiftUI

enum Skin: String, CaseIterable, Identifiable {
    case mizzle = "Mizzle"
    case black = "Black"
    case sunset = "Sunset"
    case neon = "Neon"
    case ocean = "Ocean"
    case cover = "Cover"
    var id: String { rawValue }
}

/// The colours of the chosen skin. Every accent is light enough to carry black symbols.
@MainActor
final class Look: ObservableObject {
    @Published var skin = Skin(rawValue: UserDefaults.standard.string(forKey: "skin") ?? "") ?? .mizzle {
        didSet { UserDefaults.standard.set(skin.rawValue, forKey: "skin") }
    }
    // The last cover's colour stays until another cover arrives.
    @Published private var fromCover = CoverTint.RGB(r: 0.24, g: 0.65, b: 1)

    /// The red for a button that's on, or has just been pressed. The same on every skin.
    static let pressed = Color(red: 1, green: 0.27, blue: 0.23)

    var accent: Color { Self.accent(skin, cover: fromCover) }
    var surface: Color { skin == .mizzle ? Color(red: 0.082, green: 0.09, blue: 0.11) : Color.white.opacity(0.09) }
    var backdrop: LinearGradient { Self.backdrop(skin, cover: fromCover) }
    var swatchCover: CoverTint.RGB { fromCover }

    static func accent(_ skin: Skin, cover: CoverTint.RGB) -> Color {
        switch skin {
        case .mizzle: return Color(red: 0.24, green: 0.65, blue: 1)
        case .black: return Color(red: 0.95, green: 0.95, blue: 0.97)
        case .sunset: return Color(red: 1, green: 0.58, blue: 0.36)
        case .neon: return Color(red: 1, green: 0.38, blue: 0.84)
        case .ocean: return Color(red: 0.28, green: 0.87, blue: 0.8)
        case .cover: return Color(red: cover.r, green: cover.g, blue: cover.b)
        }
    }
    static func backdrop(_ skin: Skin, cover: CoverTint.RGB) -> LinearGradient {
        let colors: [Color]
        switch skin {
        case .mizzle, .black: colors = [.black, .black]
        case .sunset: colors = [Color(red: 0.36, green: 0.11, blue: 0.2), Color(red: 0.16, green: 0.05, blue: 0.09), .black]
        case .neon: colors = [Color(red: 0.24, green: 0.05, blue: 0.4), Color(red: 0.1, green: 0.02, blue: 0.2), .black]
        case .ocean: colors = [Color(red: 0.02, green: 0.24, blue: 0.32), Color(red: 0.01, green: 0.1, blue: 0.16), .black]
        case .cover: colors = [Color(red: cover.r * 0.32, green: cover.g * 0.32, blue: cover.b * 0.32),
                               Color(red: cover.r * 0.12, green: cover.g * 0.12, blue: cover.b * 0.12), .black]
        }
        return LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
    }

    /// Shrinks the cover to a few hundred dots and picks its main colour.
    func take(_ image: UIImage?) {
        guard let picture = image?.cgImage else { return }
        let side = 20
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(picture, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return }
        let next = CoverTint.pick(pixels)
        if next != fromCover { fromCover = next }
    }
}

/// Puts the skin's background behind a screen, in place of the system's own.
struct Skinned: ViewModifier {
    @EnvironmentObject private var look: Look
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background { look.backdrop.ignoresSafeArea() }
    }
}

extension View {
    func skinned() -> some View { modifier(Skinned()) }
    func barBackground() -> some View { modifier(BarBackground()) }
}

/// Behind the small player at the bottom.
private struct BarBackground: ViewModifier {
    @EnvironmentObject private var look: Look
    func body(content: Content) -> some View {
        content.background {
            ZStack {
                Color.black
                look.accent.opacity(look.skin == .mizzle || look.skin == .black ? 0.1 : 0.17)
            }.ignoresSafeArea()
        }
    }
}

struct SkinPicker: View {
    @EnvironmentObject private var look: Look
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(Skin.allCases) { skin in
                    Button { look.skin = skin } label: { swatch(skin) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(skin.rawValue) skin")
                        .accessibilityAddTraits(look.skin == skin ? .isSelected : [])
                }
            }.padding(.vertical, 6)
        }
    }
    private func swatch(_ skin: Skin) -> some View {
        let accent = Look.accent(skin, cover: look.swatchCover)
        return VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Look.backdrop(skin, cover: look.swatchCover))
                .frame(width: 58, height: 78)
                .overlay { Circle().fill(accent).frame(width: 24, height: 24) }
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(look.skin == skin ? accent : Color.white.opacity(0.2), lineWidth: look.skin == skin ? 3 : 1)
                }
            Text(skin.rawValue).font(.caption).foregroundStyle(look.skin == skin ? Color.primary : Color.secondary)
        }
    }
}

/// The strip of letters down the side. Tap one, or slide along it.
struct LetterStrip: View {
    let letters: [Letter]
    let jump: (String) -> Void
    @EnvironmentObject private var look: Look
    @State private var current: String?
    private let step: CGFloat = 15

    var body: some View {
        VStack(spacing: 0) {
            ForEach(letters) { letter in
                Text(letter.label).font(.system(size: 11, weight: .bold))
                    .foregroundStyle(current == letter.label ? Color.white : look.accent)
                    .frame(width: 24, height: step)
            }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard !letters.isEmpty else { return }
                let slot = min(letters.count - 1, max(0, Int(value.location.y / step)))
                let letter = letters[slot]
                if letter.label != current {
                    current = letter.label
                    jump(letter.target)
                }
            }
            .onEnded { _ in current = nil })
        .overlay(alignment: .leading) {
            if let current {
                Text(current).font(.largeTitle.bold()).foregroundStyle(.black)
                    .frame(width: 64, height: 64)
                    .background(look.accent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .fixedSize()
                    .offset(x: -84)
                    .allowsHitTesting(false)
            }
        }
        .sensoryFeedback(.selection, trigger: current)
        .accessibilityHidden(true)
    }
}
