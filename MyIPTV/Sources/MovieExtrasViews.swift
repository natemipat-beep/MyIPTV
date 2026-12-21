import SwiftUI

/// Horizontal "Cast" row for the movie page (TMDb credits).
struct MovieCastRow: View {
    let cast: [TMDBService.CastMember]

    var body: some View {
        if !cast.isEmpty {
            VStack(alignment: .leading, spacing: 20) {
                Text(tr("Cast", "Distribution"))
                    .font(.system(size: 34, weight: .bold))
                    .padding(.leading, 90)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 40) {
                        ForEach(cast) { member in
                            CastCard(member: member)
                        }
                    }
                    .padding(.horizontal, 90)
                    .padding(.vertical, 24)
                }
            }
            .focusSection()
        }
    }
}

private struct CastCard: View {
    let member: TMDBService.CastMember

    private var initials: String {
        member.name.split(separator: " ").prefix(2)
            .compactMap { $0.first.map(String.init) }.joined().uppercased()
    }

    var body: some View {
        Button {
            // Informational only.
        } label: {
            VStack(spacing: 10) {
                ZStack {
                    Circle().fill(LinearGradient(colors: [Theme.cardTop, Theme.cardBottom],
                                                 startPoint: .top, endPoint: .bottom))
                    CachedAsyncImage(url: member.profileURL, maxWidth: 300) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Text(initials)
                            .font(.system(size: 48, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
                .frame(width: 170, height: 170)
                .clipShape(Circle())

                Text(member.name)
                    .font(.system(size: 20, weight: .bold))
                    .lineLimit(1)
                if let character = member.character, !character.isEmpty {
                    Text(character)
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(width: 190)
            .padding(.vertical, 8)
        }
        .buttonStyle(.card)
    }
}

/// "More like this in your library" poster row.
struct MovieSimilarRow: View {
    let movies: [VODItem]
    let onSelect: (VODItem) -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        if !movies.isEmpty {
            VStack(alignment: .leading, spacing: 20) {
                Text(tr("More like this in your library", "Dans votre bibliothèque"))
                    .font(.system(size: 34, weight: .bold))
                    .padding(.leading, 90)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 40) {
                        ForEach(movies) { item in
                            PosterCard(title: item.displayName,
                                       imageURL: item.posterURLValue,
                                       isWatched: model.isWatched(item),
                                       criticScore: ReviewStore.shared.criticByMovie[item.id]) {
                                onSelect(item)
                            }
                            .frame(width: 240)
                        }
                    }
                    .padding(.horizontal, 90)
                    .padding(.vertical, 24)
                }
            }
            .focusSection()
        }
    }
}
