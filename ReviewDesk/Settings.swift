import Foundation

/// Claves de la configuración guardada en UserDefaults. El token no está
/// aquí: se guarda solo en el Llavero.
enum SettingsKey {
    static let apiBaseURL = "apiBaseURL"
    static let owner = "repositoryOwner"
    static let repository = "repositoryName"
    static let ignoredAuthors = "ignoredAuthors"
    static let blockingLabels = "blockingLabels"
    static let blockingTitleTerms = "blockingTitleTerms"
    static let visitedPullRequests = "visitedPullRequests"
    static let autoRefreshMinutes = "autoRefreshMinutes"
    static let showsMenuBarIcon = "showsMenuBarIcon"
    static let sendsNotifications = "sendsNotifications"
    static let savedFilters = "savedFilters"
    static let reviewRequestTemplate = "reviewRequestTemplate"
}

/// URLs de la API de GitHub: GitHub.com o GitHub Enterprise Server.
enum GitHubAPI {
    static let defaultBaseURL = "https://api.github.com"

    /// URL base normalizada (sin barra final). Solo https, para no enviar el
    /// token sin cifrar.
    static func baseURL(from text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty,
              url.query == nil, url.fragment == nil else { return nil }
        return url
    }

    /// Ruta relativa (`/user`) o URL absoluta (enlace `next` de la paginación).
    /// Una URL absoluta solo se acepta en el mismo host: el token no sale de él.
    static func url(for path: String, base: URL) -> URL? {
        if path.hasPrefix("/") { return URL(string: base.absoluteString + path) }
        guard let url = URL(string: path), url.scheme?.lowercased() == "https",
              url.host?.lowercased() == base.host?.lowercased() else { return nil }
        return url
    }

    /// GitHub.com: `<base>/graphql`. Enterprise Server: `/api/v3` → `/api/graphql`.
    static func graphQLURL(base: URL) -> URL? {
        let text = base.absoluteString
        if text.hasSuffix("/api/v3") { return URL(string: String(text.dropLast(3)) + "/graphql") }
        return URL(string: text + "/graphql")
    }
}

/// Configuración de conexión leída de UserDefaults.
struct ConnectionSettings: Equatable {
    let baseURL: URL
    let owner: String
    let repository: String

    /// Identifica lo cargado: cambiar servidor o repositorio reinicia los datos.
    var key: String { "\(baseURL.absoluteString)|\(owner)/\(repository)" }
    var name: RepositoryName { RepositoryName(owner: owner, name: repository) }

    static func load(from defaults: UserDefaults = .standard) throws -> ConnectionSettings {
        let text = defaults.string(forKey: SettingsKey.apiBaseURL) ?? GitHubAPI.defaultBaseURL
        guard let baseURL = GitHubAPI.baseURL(from: text) else { throw ConfigurationError.invalidAPIURL }
        let owner = (defaults.string(forKey: SettingsKey.owner) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let repository = (defaults.string(forKey: SettingsKey.repository) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !owner.isEmpty, !repository.isEmpty else { throw ConfigurationError.missingRepository }
        return ConnectionSettings(baseURL: baseURL, owner: owner, repository: repository)
    }
}

enum ConfigurationError: LocalizedError, Equatable {
    case invalidAPIURL, missingRepository

    var errorDescription: String? {
        switch self {
        case .invalidAPIURL: "La URL de la API no es válida: debe empezar por https://."
        case .missingRepository: "Indica el propietario y el repositorio en Ajustes."
        }
    }
}

/// Reglas configurables de «Para revisar». Valores en minúsculas.
struct ReviewRules: Equatable {
    static let defaultIgnoredAuthors = "dependabot[bot], renovate[bot]"
    static let defaultBlockingLabels = "blocked, do-not-review, wip, hold"
    static let defaultBlockingTitleTerms = "wip, do not merge"
    static let `default` = ReviewRules(
        ignoredAuthors: list(defaultIgnoredAuthors),
        blockingLabels: list(defaultBlockingLabels),
        blockingTitleTerms: list(defaultBlockingTitleTerms)
    )

    var ignoredAuthors: [String]
    var blockingLabels: [String]
    var blockingTitleTerms: [String]
    static func list(_ text: String) -> [String] {
        text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    static func load(from defaults: UserDefaults = .standard) -> ReviewRules {
        ReviewRules(
            ignoredAuthors: list(defaults.string(forKey: SettingsKey.ignoredAuthors) ?? defaultIgnoredAuthors),
            blockingLabels: list(defaults.string(forKey: SettingsKey.blockingLabels) ?? defaultBlockingLabels),
            blockingTitleTerms: list(defaults.string(forKey: SettingsKey.blockingTitleTerms) ?? defaultBlockingTitleTerms)
        )
    }
}
