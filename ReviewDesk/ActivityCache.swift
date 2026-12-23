import Foundation

/// Reviews, comentarios e hilos de una PR, tal como llegan de GitHub.
struct PullRequestActivity {
    let reviews: [GitHubReview]
    let issueComments: [GitHubComment]
    let inlineComments: [GitHubComment]
    let threads: [ReviewThreadInfo]
    /// Los hilos no se pudieron leer y se dedujeron de los comentarios.
    var hasApproximateThreads = false
}

/// Lo que delata que la actividad de una PR ha cambiado. Resolver un hilo no cambia
/// `updatedAt`, y por eso se compara también el estado de cada uno.
struct ActivityStamp: Equatable {
    let updatedAt: Date
    let head: String
    let reviewCount: Int
    let commentCount: Int
    let resolvedThreads: [Bool]
}

/// Actividad de las PR abiertas de la última carga, para no volver a pedir la que no
/// ha cambiado. Solo está en memoria: no deja contenido privado en disco.
struct ActivityCache {
    /// Servidor, repositorio y usuario a los que pertenece: con otros no se usa.
    let key: String
    private var entries: [Int: (stamp: ActivityStamp, activity: PullRequestActivity)] = [:]

    init(key: String = "") { self.key = key }

    var isEmpty: Bool { entries.isEmpty }

    func activity(of number: Int, stamp: ActivityStamp?) -> PullRequestActivity? {
        guard let stamp, let entry = entries[number], entry.stamp == stamp else { return nil }
        return entry.activity
    }

    /// Sin sello no se podría saber si ha cambiado, así que no se guarda.
    mutating func store(_ activity: PullRequestActivity, of number: Int, stamp: ActivityStamp?) {
        guard let stamp, !activity.hasApproximateThreads else { return }
        entries[number] = (stamp, activity)
    }
}
