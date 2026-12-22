import SwiftUI

/// The rows of Home below the banner.
enum HomeRow: String, CaseIterable, Identifiable {
    case watching
    case channels
    case new
    case genres

    var id: String { rawValue }

    var title: String {
        switch self {
        case .watching: return tr("Continue Watching", "Continuer à regarder")
        case .channels: return tr("Your channels, on now", "Vos chaînes, en ce moment")
        case .new: return tr("New for you", "Nouveautés pour vous")
        case .genres: return tr("Genres", "Genres")
        }
    }

    var symbol: String {
        switch self {
        case .watching: return "play.circle"
        case .channels: return "tv"
        case .new: return "sparkles"
        case .genres: return "square.grid.2x2"
        }
    }
}

/// Order and visibility of the Home rows, saved as text (names separated by commas).
enum HomeLayout {
    static let orderKey = "home.rows.order"
    static let hiddenKey = "home.rows.hidden"
    /// Name of the banner in the hidden list.
    static let banner = "banner"

    /// Every row once: the saved order, then the rows it doesn't know.
    static func order(_ stored: String) -> [HomeRow] {
        var rows: [HomeRow] = []
        for row in stored.split(separator: ",").compactMap({ HomeRow(rawValue: String($0)) }) + HomeRow.allCases
        where !rows.contains(row) {
            rows.append(row)
        }
        return rows
    }

    static func moving(_ row: HomeRow, by step: Int, in stored: String) -> String {
        var rows = order(stored)
        guard let from = rows.firstIndex(of: row), rows.indices.contains(from + step) else { return stored }
        rows.swapAt(from, from + step)
        return rows.map(\.rawValue).joined(separator: ",")
    }

    static func isHidden(_ name: String, in stored: String) -> Bool {
        stored.split(separator: ",").contains { $0 == name }
    }

    static func toggling(_ name: String, in stored: String) -> String {
        var names = stored.split(separator: ",").map(String.init)
        if names.contains(name) {
            names.removeAll { $0 == name }
        } else {
            names.append(name)
        }
        return names.joined(separator: ",")
    }
}

/// "Customize Home": move, show or hide each row.
struct HomeCustomizeView: View {
    @AppStorage(HomeLayout.orderKey) private var orderRaw = ""
    @AppStorage(HomeLayout.hiddenKey) private var hiddenRaw = ""

    var body: some View {
        ZStack {
            AppBackground()

            VStack(alignment: .leading, spacing: 24) {
                Text(tr("Customize Home", "Personnaliser l’accueil"))
                    .font(.system(size: 56, weight: .heavy))
                Text(tr("Changes apply right away. Press Back when you're done.",
                        "Les changements s’appliquent tout de suite. Appuyez sur Retour pour terminer."))
                    .font(.system(size: 26))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 16)

                line(name: HomeLayout.banner, title: tr("Banner at the top", "Bannière du haut"),
                     symbol: "photo", row: nil)
                ForEach(HomeLayout.order(orderRaw)) { row in
                    line(name: row.rawValue, title: row.title, symbol: row.symbol, row: row)
                }

                Button {
                    withAnimation { orderRaw = "" }
                    hiddenRaw = ""
                } label: {
                    Label(tr("Reset", "Réinitialiser"), systemImage: "arrow.counterclockwise")
                }
                .padding(.top, 20)
            }
            .frame(width: 1300, alignment: .leading)
        }
    }

    private func line(name: String, title: String, symbol: String, row: HomeRow?) -> some View {
        let isHidden = HomeLayout.isHidden(name, in: hiddenRaw)
        return HStack(spacing: 20) {
            Image(systemName: symbol)
                .font(.system(size: 30))
                .frame(width: 50)
            Text(title)
                .font(.system(size: 30, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 20)
            if let row {
                // Never disabled at the ends: the remote would lose its place.
                Button {
                    withAnimation { orderRaw = HomeLayout.moving(row, by: -1, in: orderRaw) }
                } label: {
                    Image(systemName: "chevron.up")
                }
                .accessibilityLabel(tr("Move up", "Monter"))
                Button {
                    withAnimation { orderRaw = HomeLayout.moving(row, by: 1, in: orderRaw) }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .accessibilityLabel(tr("Move down", "Descendre"))
            }
            Button {
                hiddenRaw = HomeLayout.toggling(name, in: hiddenRaw)
            } label: {
                Label(isHidden ? tr("Hidden", "Masqué") : tr("Shown", "Affiché"),
                      systemImage: isHidden ? "eye.slash" : "eye")
                    .frame(width: 210)
            }
        }
        .foregroundStyle(isHidden ? .secondary : .primary)
        .focusSection()
    }
}
