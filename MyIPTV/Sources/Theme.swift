import SwiftUI

/// Visual style: dark gradient background, glassy panels, big focusable cards.
enum Theme {
    static let backgroundTop = Color(red: 0.06, green: 0.07, blue: 0.14)
    static let backgroundBottom = Color(red: 0.02, green: 0.02, blue: 0.05)
    static let accent = Color(red: 0.36, green: 0.55, blue: 1.0)
    static let cardTop = Color(red: 0.17, green: 0.19, blue: 0.30)
    static let cardBottom = Color(red: 0.09, green: 0.10, blue: 0.17)
    static let panel = Color.white.opacity(0.06)
}

struct AppBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Theme.backgroundTop, Theme.backgroundBottom],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Theme.accent.opacity(0.18), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 1100)
        }
        .ignoresSafeArea()
    }
}

/// Sidebar row style: white pill with dark text when focused, subtle tint when selected.
struct SidebarButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        SidebarButtonBody(configuration: configuration, isSelected: isSelected)
    }
}

private struct SidebarButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isSelected: Bool
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        configuration.label
            .font(.system(size: 30, weight: isSelected ? .semibold : .regular))
            .lineLimit(1)
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(isFocused ? Color.black : Color.white.opacity(isSelected ? 1 : 0.75))
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isFocused ? Color.white
                          : (isSelected ? Theme.accent.opacity(0.35) : Color.clear))
            )
            .scaleEffect(isFocused ? 1.04 : 1)
            .shadow(color: .black.opacity(isFocused ? 0.4 : 0), radius: 16, y: 8)
            .animation(.easeOut(duration: 0.15), value: isFocused)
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
