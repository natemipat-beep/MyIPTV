import SwiftUI

/// Settings → Live TV categories: show or hide each category of the side menu.
/// The search box narrows the list, and "Show all" / "Hide all" act on what's listed
/// (e.g. type "AR" then "Hide all" to hide every Arabic category at once).
struct LiveCategorySettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var categories: [LiveCategory] = []
    @State private var isLoading = true
    @State private var errorText: String?
    @State private var filter = ""

    private var listed: [LiveCategory] {
        let query = filter.trimmingCharacters(in: .whitespaces)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        guard !query.isEmpty else { return categories }
        return categories.filter {
            $0.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(query)
        }
    }

    private var shownCount: Int { categories.filter { !model.isHidden(category: $0.id) }.count }

    var body: some View {
        ZStack {
            AppBackground()

            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .firstTextBaseline) {
                    Text(tr("Live TV categories", "Catégories Télé en direct"))
                        .font(.system(size: 48, weight: .bold))
                    Spacer()
                    if !categories.isEmpty {
                        Text(tr("\(shownCount) of \(categories.count) shown",
                                "\(shownCount) sur \(categories.count) affichées"))
                            .font(.system(size: 26))
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 20) {
                    TextField(tr("Filter categories (e.g. FR, Sports)", "Filtrer les catégories (ex. FR, Sports)"),
                              text: $filter)
                        .autocorrectionDisabled()
                        .frame(maxWidth: 700)

                    Button {
                        model.setHidden(false, categories: listed.map(\.id))
                    } label: {
                        Label(filter.isEmpty ? tr("Show all", "Tout afficher") : tr("Show listed", "Afficher la liste"),
                              systemImage: "eye")
                    }

                    Button {
                        model.setHidden(true, categories: listed.map(\.id))
                    } label: {
                        Label(filter.isEmpty ? tr("Hide all", "Tout masquer") : tr("Hide listed", "Masquer la liste"),
                              systemImage: "eye.slash")
                    }
                }
                .focusSection()

                if isLoading {
                    ProgressView(tr("Loading categories…", "Chargement des catégories…"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorText {
                    Text(errorText)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 24), GridItem(.flexible(), spacing: 24)],
                                  spacing: 14) {
                            ForEach(listed) { category in
                                let hidden = model.isHidden(category: category.id)
                                Button {
                                    model.setHidden(!hidden, category: category.id)
                                } label: {
                                    HStack(spacing: 16) {
                                        Image(systemName: hidden ? "eye.slash" : "checkmark.circle.fill")
                                            .font(.system(size: 26))
                                            .frame(width: 34)
                                        Text(category.name)
                                            .font(.system(size: 26, weight: .medium))
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                        Text(hidden ? tr("Hidden", "Masquée") : tr("Shown", "Affichée"))
                                            .font(.system(size: 20))
                                            .opacity(0.7)
                                    }
                                    .opacity(hidden ? 0.55 : 1)
                                }
                                .buttonStyle(CategoryToggleStyle())
                            }
                        }
                        .padding(.vertical, 10)
                    }
                    .scrollClipDisabled()
                    .focusSection()
                }
            }
            .padding(.horizontal, 80)
            .padding(.vertical, 50)
        }
        .onExitCommand { dismiss() }
        .task { await load() }
    }

    private func load() async {
        guard let client = model.client else {
            isLoading = false
            errorText = tr("Not logged in.", "Non connecté.")
            return
        }
        do {
            categories = try await client.liveCategories()
        } catch {
            errorText = error.localizedDescription
        }
        isLoading = false
    }
}

/// Category row: dark normally, white with dark text when focused.
private struct CategoryToggleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CategoryToggleBody(configuration: configuration)
    }
}

private struct CategoryToggleBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        configuration.label
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(isFocused ? Color.black : Color.white)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isFocused ? Color.white : Color.white.opacity(0.07))
            )
            .scaleEffect(isFocused ? 1.03 : 1)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}
