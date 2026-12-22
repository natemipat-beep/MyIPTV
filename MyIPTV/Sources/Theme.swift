import SwiftUI

/// Visual style: pure black background, neutral dark-grey cards, white focus highlights.
enum Theme {
    static let backgroundTop = Color.black
    static let backgroundBottom = Color.black
    static let accent = Color(white: 0.85)
    static let cardTop = Color(white: 0.16)
    static let cardBottom = Color(white: 0.09)
    static let panel = Color.white.opacity(0.07)
}

struct AppBackground: View {
    var body: some View {
        Color.black
            .ignoresSafeArea()
    }
}

/// Sidebar row style: white pill with dark text when focused, subtle tint when selected.
struct SidebarButtonStyle: ButtonStyle {
    let isSelected: Bool
    /// Smaller text and padding, for the narrow app side menu.
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        SidebarButtonBody(configuration: configuration, isSelected: isSelected, compact: compact)
    }
}

private struct SidebarButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isSelected: Bool
    let compact: Bool
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        configuration.label
            .font(.system(size: compact ? 22 : 25, weight: isSelected ? .semibold : .regular))
            .lineLimit(1)
            .padding(.horizontal, compact ? 16 : 20)
            .padding(.vertical, compact ? 10 : 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(isFocused ? Color.black : Color.white.opacity(isSelected ? 1 : 0.75))
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isFocused ? Color.white
                          : (isSelected ? Color.white.opacity(0.14) : Color.clear))
            )
            // Side menu: a small bar marks what is being shown, apart from the white focus.
            .overlay(alignment: .leading) {
                if compact && isSelected && !isFocused {
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 4, height: 22)
                        .padding(.leading, 4)
                }
            }
            .scaleEffect(isFocused ? 1.04 : 1)
            .shadow(color: .black.opacity(isFocused ? 0.4 : 0), radius: 16, y: 8)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

/// Loading placeholder: a dark rounded rectangle with a soft highlight sweeping left to right.
/// The sweep is skipped when `animated` is false or Reduce Motion is on.
struct ShimmerPlaceholder: View {
    var cornerRadius: CGFloat = 12
    var animated: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = 0   // 0 = highlight fully left of the shape, 1 = fully right

    var body: some View {
        if animated && !reduceMotion {
            sweeping
        } else {
            // Static: nothing to measure or animate.
            shape
        }
    }

    private var shape: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.white.opacity(0.08))
    }

    private var sweeping: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            shape
                .overlay(
                    LinearGradient(colors: [.clear, Color.white.opacity(0.10), .clear],
                                   startPoint: .leading,
                                   endPoint: .trailing)
                        .frame(width: width)
                        .offset(x: -width + phase * 2 * width)
                )
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .onAppear {
            withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) {
                phase = 1
            }
        }
    }
}

struct SectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 38, weight: .bold))
            .foregroundStyle(.white)
    }
}

/// Thin rounded progress bar (watch progress, programme progress).
struct ThinProgressBar: View {
    let value: Double
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.3))
                Capsule()
                    .fill(Color.white)
                    .frame(width: proxy.size.width * CGFloat(min(max(value, 0), 1)))
            }
        }
        .frame(height: height)
    }
}

/// Action buttons on detail pages: icon only, or icon + text (Settings → Movies and series).
struct DetailButtonLabelStyle: LabelStyle {
    let showTitle: Bool

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if showTitle {
            HStack(spacing: 12) {
                configuration.icon
                configuration.title
            }
        } else {
            configuration.icon
                .padding(.horizontal, 6)
        }
    }
}

/// Number of posters per row in Movies and Series (Settings → Movies and series).
enum PosterLayout {
    static let storageKey = "ui.postersPerRow"
    static let defaultCount = 5
    static let spacing: CGFloat = 40

    static func columns(_ count: Int) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top),
              count: min(max(count, 4), 6))
    }
}
