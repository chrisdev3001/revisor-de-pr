import Foundation

/// Autor elegido en «Mergeadas».
enum MergedAuthor: Hashable, Codable {
    case currentUser
    case all
    case login(String)

    /// Login que se busca, o nil para todos los autores.
    func login(currentUser: String) -> String? {
        switch self {
        case .currentUser: currentUser
        case .all: nil
        case .login(let login): login
        }
    }
}

/// Búsqueda de PR mergeadas en una rama, de la actualizada más recientemente a
/// la más antigua, en páginas de `pageSize`.
enum MergedSearch {
    static let pageSize = 10
    /// Rama base que se muestra al abrir la pestaña.
    static let defaultBaseBranch = "develop"

    /// Solo `develop` y `release/*` se ofrecen en el selector de ramas.
    static func isOfferedBranch(_ name: String) -> Bool {
        name == defaultBaseBranch || (name.hasPrefix("release/") && name.count > "release/".count)
    }

    /// Hasta dónde ha llegado la búsqueda. Pagina por fecha de actualización y
    /// no por número de página, así no la corta el tope de 1000 resultados.
    struct Progress {
        private(set) var seen: Set<Int> = []
        private(set) var oldestUpdate: Date?
        private(set) var isExhausted = false

        /// La página siguiente incluye el segundo de la última PR vista, por si
        /// hay otras actualizadas en ese mismo segundo.
        var searchBefore: Date? { oldestUpdate?.addingTimeInterval(1) }

        mutating func record(_ found: [(number: Int, updatedAt: Date)], totalCount: Int) {
            let previousCount = seen.count
            seen.formUnion(found.map(\.number))
            if let oldest = found.map(\.updatedAt).min() { oldestUpdate = oldest }
            isExhausted = totalCount <= found.count || seen.count == previousCount
        }

        /// Las `limit` PR mergeadas más recientes que ya son definitivas. El merge
        /// actualiza la PR, así que lo que falta por buscar solo puede haberse
        /// mergeado antes de `oldestUpdate`.
        func visible(_ items: some Sequence<PullRequestItem>, limit: Int) -> [PullRequestItem] {
            let cutoff = isExhausted ? .distantPast : (oldestUpdate ?? .distantFuture)
            return Array(items.filter { $0.date >= cutoff }.sorted { $0.date > $1.date }.prefix(limit))
        }
    }

    /// `author` nil busca las de todos los autores.
    static func query(owner: String, repository: String, base: String, author: String?, before: Date?) -> String {
        // `Progress` necesita las más recientes primero: en GraphQL el orden va en la búsqueda.
        var terms = ["is:pr", "is:merged", "repo:\(owner)/\(repository)", "base:\(quoted(base))"]
        if let author { terms.append("author:\(author)") }
        terms.append("sort:updated-desc")
        if let before { terms.append("updated:<\(format(before))") }
        return terms.joined(separator: " ")
    }

    /// Instante exacto en UTC con desfase explícito, como pide la sintaxis de GitHub.
    static func format(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'+00:00'"
        return formatter.string(from: date)
    }

    /// Entre comillas si la rama lleva caracteres que la búsqueda partiría.
    static func quoted(_ branch: String) -> String {
        branch.contains(where: { $0.isWhitespace || $0 == ":" }) ? "\"\(branch)\"" : branch
    }

    static func startOfMonth(_ date: Date, calendar: Calendar = .current) -> Date {
        calendar.dateInterval(of: .month, for: date)!.start
    }

}
