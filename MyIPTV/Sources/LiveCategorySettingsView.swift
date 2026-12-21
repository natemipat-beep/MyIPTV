import SwiftUI

/// Settings → My channels: two columns. Left = categories, right = channels of the selected category.
/// Remote: press a category to select it (its channels appear on the right); the big button on top of the
/// right column shows or hides the whole category (long-press a category row does the same);
/// press a channel to switch it on or off. The filter box narrows both columns by name, and
/// "Show all" / "Hide all" act on the channels listed on the right (e.g. type "BBC" then "Show all").
struct LiveCategorySettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(LineupStore.self) private var lineup
    @Environment(\.dismiss) private var dismiss

    @State private var filter = ""
    @State private var selectedID: String?

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private var query: String { Self.fold(filter.trimmingCharacters(in: .whitespaces)) }

    private var listedCategories: [LiveCategory] {
        guard !query.isEmpty else { return lineup.allCategories }
        return lineup.allCategories.filter { Self.fold($0.name).contains(query) }
    }

    /// The category whose channels are shown on the right.
    private var selectedCategory: LiveCategory? {
        let list = listedCategories
        if let selectedID, let match = list.first(where: { $0.id == selectedID }) { return match }
        return list.first
    }

    private var listedChannels: [Channel] {
        guard let category = selectedCategory else { return [] }
        let all = lineup.channelsByCategory[category.id] ?? []
        guard !query.isEmpty else { return all }
        return all.filter { Self.fold($0.name).contains(query) }
    }

    var body: some View {
        ZStack {
            AppBackground()

            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .firstTextBaseline) {
                    Text(tr("My channels", "Mes chaînes"))
                        .font(.system(size: 48, weight: .bold))
                    Spacer()
                    if lineup.isLoaded || !lineup.allChannels.isEmpty {
                        Text(tr("\(lineup.lineup.count) channels in your list",
                                "\(lineup.lineup.count) chaînes dans votre liste"))
                            .font(.system(size: 26))
                            .foregroundStyle(.secondary)
                    }
                }

                if lineup.allCategories.isEmpty {
                    if lineup.isLoading {
                        ProgressView(tr("Loading channels…", "Chargement des chaînes…"))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Text(lineup.errorText ?? tr("No channels found.", "Aucune chaîne trouvée."))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    filterRow
                    columns
                }
            }
            .padding(.horizontal, 80)
            .padding(.vertical, 50)
        }
        .onExitCommand { dismiss() }
        .task { await load() }
    }

    // MARK: Filter and bulk buttons

    private var filterRow: some View {
        HStack(spacing: 20) {
            TextField(tr("Filter (e.g. FR, Sports)", "Filtrer (ex. FR, Sports)"), text: $filter)
                .autocorrectionDisabled()
                .frame(maxWidth: 700)

            Button {
                lineup.setChannels(listedChannels.map(\.id), shown: true)
            } label: {
                Label(tr("Show all", "Tout afficher"), systemImage: "eye")
            }
            .disabled(listedChannels.isEmpty)

            Button {
                lineup.setChannels(listedChannels.map(\.id), shown: false)
            } label: {
                Label(tr("Hide all", "Tout masquer"), systemImage: "eye.slash")
            }
            .disabled(listedChannels.isEmpty)
        }
        .focusSection()
    }

    // MARK: Two columns

    private var columns: some View {
        GeometryReader { proxy in
            HStack(alignment: .top, spacing: 40) {
                categoriesColumn
                    .frame(width: proxy.size.width * 0.4)
                    .focusSection()
                channelsColumn
                    .frame(maxWidth: .infinity)
                    .focusSection()
            }
        }
    }

    private var categoriesColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("Categories", "Catégories"))
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(.secondary)

            if listedCategories.isEmpty {
                Text(tr("No match.", "Aucun résultat."))
                    .foregroundStyle(.secondary)
            }

            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(listedCategories) { category in
                        categoryRow(category)
                    }
                }
                .padding(.vertical, 10)
            }
            .scrollClipDisabled()
        }
    }

    private func categoryRow(_ category: LiveCategory) -> some View {
        let shown = lineup.isShown(category: category.id)
        let isSelected = selectedCategory?.id == category.id
        return Button {
            selectedID = category.id
        } label: {
            HStack(spacing: 14) {
                Image(systemName: shown ? "checkmark.circle.fill" : "eye.slash")
                    .font(.system(size: 24))
                    .frame(width: 32)
                Text(category.name)
                    .font(.system(size: 26, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text("\(lineup.shownCount(in: category.id))/\(lineup.totalCount(in: category.id))")
                    .font(.system(size: 22))
                    .opacity(0.7)
            }
            .opacity(shown ? 1 : 0.55)
        }
        .buttonStyle(LineupRowStyle(isSelected: isSelected))
        .contextMenu {
            Button {
                lineup.setCategory(category.id, shown: !shown)
            } label: {
                Label(shown ? tr("Hide this category", "Masquer cette catégorie")
                            : tr("Show this category", "Afficher cette catégorie"),
                      systemImage: shown ? "eye.slash" : "eye")
            }
        }
    }

    private var channelsColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let category = selectedCategory {
                let shown = lineup.isShown(category: category.id)
                HStack(spacing: 20) {
                    Text(category.name)
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }

                Button {
                    lineup.setCategory(category.id, shown: !shown)
                } label: {
                    Label(shown ? tr("Hide this category", "Masquer cette catégorie")
                                : tr("Show this category", "Afficher cette catégorie"),
                          systemImage: shown ? "eye.slash" : "eye")
                        .frame(maxWidth: .infinity)
                }

                if listedChannels.isEmpty {
                    Text(tr("No channels.", "Aucune chaîne."))
                        .foregroundStyle(.secondary)
                        .padding(.top, 20)
                }

                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(listedChannels) { channel in
                            channelRow(channel)
                        }
                    }
                    .padding(.vertical, 10)
                }
                .scrollClipDisabled()
            } else {
                Spacer()
            }
        }
    }

    private func channelRow(_ channel: Channel) -> some View {
        let shown = lineup.isShown(channel: channel.id)
        return Button {
            lineup.setChannel(channel.id, shown: !shown)
        } label: {
            HStack(spacing: 16) {
                ChannelLogo(url: channel.iconURLValue)
                    .frame(width: 80, height: 44)
                Text(channel.name)
                    .font(.system(size: 26, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(shown ? tr("Shown", "Affichée") : tr("Hidden", "Masquée"))
                    .font(.system(size: 20))
                    .opacity(0.7)
                Image(systemName: shown ? "checkmark.circle.fill" : "eye.slash")
                    .font(.system(size: 26))
                    .frame(width: 34)
            }
            .opacity(shown ? 1 : 0.55)
        }
        .buttonStyle(LineupRowStyle(isSelected: false))
    }

    private func load() async {
        guard let client = model.client else {
            return
        }
        await lineup.load(client: client, hiddenCategoryIDs: model.hiddenLiveCategoryIDs)
    }
}

/// Row style: dark normally, white with dark text when focused; a selected row keeps an accent outline.
private struct LineupRowStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        LineupRowBody(configuration: configuration, isSelected: isSelected)
    }
}

private struct LineupRowBody: View {
    let configuration: ButtonStyleConfiguration
    let isSelected: Bool
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        configuration.label
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(isFocused ? Color.black : Color.white)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isFocused ? Color.white : Color.white.opacity(isSelected ? 0.16 : 0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(LiveStyle.accent, lineWidth: isSelected && !isFocused ? 3 : 0)
            )
            .scaleEffect(isFocused ? 1.03 : 1)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}
