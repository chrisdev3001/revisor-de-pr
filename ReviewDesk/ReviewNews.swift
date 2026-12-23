import Foundation

/// Un aviso para el usuario, con la pestaña que hay que abrir para verlo.
struct ReviewNotice: Equatable {
    let kind: ReviewNews.Kind
    let title: String
    let body: String
}

/// Decide de qué avisar tras una actualización automática. Cada novedad se avisa
/// una sola vez, aunque la PR salga de la pestaña y vuelva a entrar.
struct ReviewNews {
    enum Kind: String, CaseIterable {
        case candidate, myTurn, readyToMerge

        var section: ReviewSection {
            switch self {
            case .candidate: .candidates
            case .myTurn: .commented
            case .readyToMerge: .mine
            }
        }

        fileprivate func includes(_ item: PullRequestItem) -> Bool {
            switch self {
            case .candidate: item.isCandidate
            case .myTurn: item.isMyTurn
            case .readyToMerge: item.isReadyToMerge
            }
        }

        /// Falta una señal que podría sacarla de la pestaña: se espera a la siguiente.
        fileprivate func mustWait(_ item: PullRequestItem) -> Bool {
            self == .candidate
                && ([nil, "unknown"].contains(item.pullRequest.mergeableState) || item.pullRequest.ciError != nil)
        }

        /// Un commit nuevo vuelve a ser novedad, salvo en las que aún no he revisado.
        fileprivate func key(_ item: PullRequestItem) -> String {
            let head = self == .candidate ? "" : item.pullRequest.head?.sha ?? ""
            return "\(rawValue)-\(item.id)-\(head)"
        }

        fileprivate func title(count: Int) -> String {
            switch self {
            case .candidate: count == 1 ? "Nueva PR para revisar" : "\(count) PR nuevas para revisar"
            case .myTurn: count == 1 ? "Te toca: hay commits nuevos" : "Te toca en \(count) PR: hay commits nuevos"
            case .readyToMerge: count == 1 ? "Tu PR está lista para mergear" : "\(count) PR tuyas listas para mergear"
            }
        }
    }

    /// Títulos que caben en un aviso; del resto solo se dice cuántas son.
    static let maximumTitles = 3

    private var seen: Set<String> = []

    /// Lo que ya se ve en la ventana no es novedad.
    mutating func markSeen(_ items: [PullRequestItem]) {
        for kind in Kind.allCases {
            seen.formUnion(items.filter(kind.includes).map(kind.key))
        }
    }

    /// Como mucho un aviso de cada tipo, con las PR que no se habían visto.
    mutating func take(from items: [PullRequestItem]) -> [ReviewNotice] {
        Kind.allCases.compactMap { kind in
            let new = items.filter { kind.includes($0) && !kind.mustWait($0) && !seen.contains(kind.key($0)) }
            guard !new.isEmpty else { return nil }
            seen.formUnion(new.map(kind.key))
            var lines = new.prefix(Self.maximumTitles).map { "#\($0.id) \($0.pullRequest.title)" }
            if new.count > Self.maximumTitles { lines.append("y \(new.count - Self.maximumTitles) más") }
            return ReviewNotice(kind: kind, title: kind.title(count: new.count), body: lines.joined(separator: "\n"))
        }
    }
}
