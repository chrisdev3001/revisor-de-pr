import Foundation

/// Cuándo toca actualizar en segundo plano. Solo decide: la carga es del modelo.
struct AutoRefresh {
    /// Minutos entre actualizaciones; 0 la desactiva.
    static let options = [0, 5, 10, 15, 30, 60]
    static let defaultMinutes = 10
    /// Cada cuánto se comprueba si toca.
    static let checkInterval: Duration = .seconds(30)

    /// Final del último intento, manual o automático, haya ido bien o mal.
    private(set) var lastAttempt: Date?
    /// GitHub ha pedido no hacer peticiones hasta entonces.
    private(set) var blockedUntil: Date?
    /// El token no vale: insistir no sirve hasta que una carga manual funcione.
    private(set) var isPaused = false

    static func minutes(from defaults: UserDefaults) -> Int {
        guard let minutes = defaults.object(forKey: SettingsKey.autoRefreshMinutes) as? Int,
              options.contains(minutes) else { return defaultMinutes }
        return minutes
    }

    /// Apunta el final de una carga. `error` es nil si fue bien.
    mutating func record(_ error: Error?, at now: Date) {
        lastAttempt = now
        blockedUntil = nil
        guard let error = error as? GitHubError else {
            if error == nil { isPaused = false }
            return
        }
        if case .rateLimited(let details) = error {
            blockedUntil = details.retryAfter.map { now.addingTimeInterval(TimeInterval($0)) } ?? details.rateLimitReset
        }
        if error.isUnauthorized { isPaused = true }
    }

    func isDue(everyMinutes minutes: Int, at now: Date) -> Bool {
        // La primera carga siempre es la del arranque o la de conectar.
        guard minutes > 0, !isPaused, let lastAttempt else { return false }
        if let blockedUntil, now < blockedUntil { return false }
        let elapsed = now.timeIntervalSince(lastAttempt)
        // Negativo si se ha atrasado el reloj: no esperar a que lo alcance.
        return elapsed < 0 || elapsed >= TimeInterval(minutes * 60)
    }
}
