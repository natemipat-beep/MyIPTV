import Foundation

/// The provider mixes English and French genre names ("Comedy", "Comédie"). Each known genre has one
/// name inside the app (the English one), so both spellings land in the same genre, and `display`
/// gives the name in the interface language. Unknown genres are kept as the provider writes them.
enum GenreNames {
    /// English name, French name, other spellings.
    private static let table: [(String, String, [String])] = [
        ("Action", "Action", []),
        ("Adventure", "Aventure", ["Adventures", "Aventures"]),
        ("Animation", "Animation", ["Animated", "Dessin animé", "Dessins animés", "Cartoon"]),
        ("Anime", "Anime", ["Animé", "Japanimation"]),
        ("Biography", "Biographie", ["Biopic", "Biographical", "Biographique"]),
        ("Christmas", "Noël", []),
        ("Comedy", "Comédie", ["Comedies", "Comédies"]),
        ("Comedy Drama", "Comédie dramatique", ["Dramedy"]),
        ("Crime", "Crime", ["Policier", "Criminal"]),
        ("Disaster", "Catastrophe", []),
        ("Documentary", "Documentaire", ["Documentaries", "Documentaires"]),
        ("Drama", "Drame", ["Drames", "Dramatique"]),
        ("Family", "Familial", ["Famille", "Familiale"]),
        ("Fantasy", "Fantastique", ["Fantaisie"]),
        ("Game Show", "Jeu télévisé", ["Jeux télévisés"]),
        ("History", "Histoire", ["Historical", "Historique"]),
        ("Horror", "Horreur", ["Épouvante", "Épouvante-Horreur"]),
        ("Kids", "Enfants", ["Children", "Enfant", "Jeunesse"]),
        ("Legal", "Judiciaire", []),
        ("Martial Arts", "Arts martiaux", []),
        ("Medical", "Médical", []),
        ("Music", "Musique", []),
        ("Musical", "Comédie musicale", []),
        ("Mystery", "Mystère", []),
        ("News", "Actualités", ["Actualité"]),
        ("Politics", "Politique", ["Political"]),
        ("Reality", "Téléréalité", ["Réalité", "Reality TV", "Télé-réalité"]),
        ("Romance", "Romance", ["Romantic", "Romantique", "Amour"]),
        ("Science Fiction", "Science-fiction", ["Sci-Fi", "SciFi", "SF"]),
        ("Short", "Court métrage", ["Courts métrages", "Short Film"]),
        ("Soap", "Feuilleton", ["Soap Opera"]),
        ("Sports", "Sport", []),
        ("Spy", "Espionnage", ["Espionage"]),
        ("Superhero", "Super-héros", ["Superheroes"]),
        ("Talk", "Talk-show", []),
        ("Thriller", "Thriller", ["Thrillers"]),
        ("TV Movie", "Téléfilm", ["Téléfilms"]),
        ("War", "Guerre", []),
        ("Western", "Western", ["Westerns"]),
    ]

    /// Any known spelling → name used inside the app.
    private static let canonicalBySpelling: [String: String] = {
        var result: [String: String] = [:]
        for (english, french, others) in table {
            for spelling in [english, french] + others { result[key(spelling)] = english }
        }
        return result
    }()

    private static let frenchByName: [String: String] = {
        var result: [String: String] = [:]
        for (english, french, _) in table { result[english] = french }
        return result
    }()

    /// Without accents, capitals, hyphens or spaces.
    private static func key(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    /// The one name a genre has inside the app.
    static func canonical(_ genre: String) -> String {
        canonicalBySpelling[key(genre)] ?? genre
    }

    /// A genre (as named inside the app) in the interface language.
    static func display(_ name: String) -> String {
        L10n.current == .french ? frenchByName[name] ?? name : name
    }

    /// "Comédie, Drama" → the genres in the interface language, each one once.
    static func localized(_ raw: String?) -> [String] {
        var seen = Set<String>()
        return CatalogParsing.parseGenres(raw)
            .map { canonical($0) }
            .filter { seen.insert($0.lowercased()).inserted }
            .map { display($0) }
    }
}
