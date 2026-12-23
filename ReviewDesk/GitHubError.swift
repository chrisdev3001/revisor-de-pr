import Foundation

enum GitHubResponse {
    static func decode<T: Decodable>(_ type: T.Type, from data: Data, http: HTTPURLResponse) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(type, from: data)
        } catch let error as DecodingError {
            throw ResponseDecodingError(
                underlying: error,
                type: String(describing: type),
                url: http.url,
                statusCode: http.statusCode,
                contentType: http.value(forHTTPHeaderField: "Content-Type"),
                body: data
            )
        }
    }
}

/// Una respuesta de GitHub que no se pudo decodificar, con lo necesario para depurarla.
struct ResponseDecodingError: LocalizedError {
    let underlying: DecodingError
    let type: String
    let url: URL?
    let statusCode: Int
    let contentType: String?
    let body: Data

    private static let maxBodyBytes = 2000

    var errorDescription: String? {
        "No se han podido leer los datos de GitHub porque la respuesta no tiene el formato esperado."
    }

    var details: String {
        let (problem, context): (String, DecodingError.Context?) = switch underlying {
        case .keyNotFound(let key, let context): ("Falta la clave «\(key.stringValue)»", context)
        case .valueNotFound(let type, let context): ("Valor nulo o ausente donde se esperaba \(type)", context)
        case .typeMismatch(let type, let context): ("El tipo no coincide: se esperaba \(type)", context)
        case .dataCorrupted(let context): ("Datos corruptos o JSON inválido", context)
        @unknown default: ("\(underlying)", nil)
        }
        let path = context?.codingPath
            .map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }
            .joined(separator: ".") ?? ""
        var lines = [
            "Petición: GET \(url?.absoluteString ?? "desconocida")",
            "Respuesta: HTTP \(statusCode) · \(contentType ?? "sin Content-Type") · \(body.count) bytes",
            "Tipo esperado: \(type)",
            "Problema: \(problem)",
            "Campo: \(path.isEmpty ? "(raíz)" : path)"
        ]
        if let description = context?.debugDescription {
            lines.append("Descripción: \(description)")
        }
        if let cause = context?.underlyingError {
            lines.append("Causa: \(cause)")
        }
        let truncated = body.count > Self.maxBodyBytes ? " (primeros \(Self.maxBodyBytes) bytes)" : ""
        lines.append("\nCuerpo\(truncated):\n\(String(decoding: body.prefix(Self.maxBodyBytes), as: UTF8.self))")
        return lines.joined(separator: "\n")
    }
}

enum ErrorReport {
    static func details(for error: Error) -> String {
        if let error = error as? ResponseDecodingError { return error.details }
        let nsError = error as NSError
        var lines = [error.localizedDescription, "", "\(nsError.domain) (código \(nsError.code))"]
        if let url = (error as? URLError)?.failingURL {
            lines.append("URL: \(url.absoluteString)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Lo que la respuesta de GitHub confirma explícitamente (cuerpo y cabeceras).
/// Nunca contiene el token.
struct GitHubErrorDetails: Equatable {
    var statusCode: Int
    /// Campo `message` del cuerpo JSON de GitHub.
    var message: String?
    /// Cabecera `X-OAuth-Scopes`: solo la envían los tokens clásicos.
    var classicScopes: String?
    /// Cabecera `X-GitHub-SSO: required; url=…`.
    var ssoRequired = false
    /// Cabecera `X-RateLimit-Reset`.
    var rateLimitReset: Date?
    /// Cabecera `Retry-After` (segundos).
    var retryAfter: Int?

    var githubSays: String {
        guard let message, !message.isEmpty else { return "" }
        return " GitHub indica: «\(message)»."
    }
}

enum GitHubError: LocalizedError {
    case invalidURL, invalidResponse
    case unauthorized(GitHubErrorDetails)
    case notFound(GitHubErrorDetails)
    case repositoryNotFound(String, GitHubErrorDetails)
    case accessDenied(GitHubErrorDetails)
    case rateLimited(GitHubErrorDetails)
    case server(GitHubErrorDetails)

    static func from(_ http: HTTPURLResponse, body: Data) -> GitHubError {
        struct Body: Decodable { let message: String? }
        let message = (try? JSONDecoder().decode(Body.self, from: body))?.message
        let details = details(http, message: message)
        let header = { (name: String) in http.value(forHTTPHeaderField: name) }

        switch http.statusCode {
        case 401:
            return .unauthorized(details)
        case 404:
            return .notFound(details)
        case 403, 429:
            let primaryLimit = header("X-RateLimit-Remaining") == "0"
            if http.statusCode == 429 || primaryLimit || details.retryAfter != nil {
                return .rateLimited(details)
            }
            return .accessDenied(details)
        default:
            return .server(details)
        }
    }

    /// GraphQL puede responder 200 con `errors` y sin datos. Como en REST, el
    /// límite de consultas se detecta solo por las cabeceras.
    static func fromGraphQL(_ http: HTTPURLResponse, message: String?) -> GitHubError {
        let details = details(http, message: message)
        if http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" || details.retryAfter != nil {
            return .rateLimited(details)
        }
        return .server(details)
    }

    private static func details(_ http: HTTPURLResponse, message: String?) -> GitHubErrorDetails {
        let header = { (name: String) in http.value(forHTTPHeaderField: name) }
        var details = GitHubErrorDetails(statusCode: http.statusCode)
        details.message = message.map { String($0.prefix(300)) }
        details.classicScopes = header("X-OAuth-Scopes")
        details.ssoRequired = header("X-GitHub-SSO")?.lowercased().hasPrefix("required") ?? false
        details.rateLimitReset = header("X-RateLimit-Reset").flatMap(TimeInterval.init)
            .map { Date(timeIntervalSince1970: $0) }
        details.retryAfter = header("Retry-After").flatMap { Int($0) }
        return details
    }

    var isRateLimit: Bool {
        if case .rateLimited = self { return true }
        return false
    }

    /// GraphQL respondió bien, pero solo con errores y sin datos.
    var isGraphQLWithoutData: Bool {
        if case .server(let details) = self { return (200..<300).contains(details.statusCode) }
        return false
    }

    var isUnauthorized: Bool {
        if case .unauthorized = self { return true }
        return false
    }

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "La dirección del repositorio no es válida."
        case .invalidResponse:
            return "GitHub devolvió una respuesta no válida."
        case .unauthorized(let details):
            return "GitHub rechazó el token (HTTP 401).\(details.githubSays)"
                + " Comprueba que lo has copiado completo; si ha caducado o se ha revocado, genera uno nuevo e introdúcelo aquí."
        case .notFound(let details):
            return "GitHub no encontró el recurso solicitado (HTTP 404).\(details.githubSays)"
        case .repositoryNotFound(let repository, let details):
            var text = "GitHub respondió 404 para \(repository). GitHub responde así tanto si el repositorio no existe como si el token no tiene acceso a él. Revisa el nombre y los permisos del token."
            if let scopes = details.classicScopes {
                let list = scopes.trimmingCharacters(in: .whitespaces)
                text += " Scopes del token clásico según GitHub: \(list.isEmpty ? "ninguno" : list)."
                    + " Para repositorios privados suele hacer falta repo."
            }
            return text
        case .accessDenied(let details):
            var text = "GitHub denegó el acceso (HTTP 403).\(details.githubSays)"
            if details.ssoRequired {
                text += " GitHub indica que el token necesita autorización SSO para esta organización: autorízalo en GitHub › Settings › Personal access tokens › Configure SSO."
            } else if details.message == nil {
                text += " Revisa los permisos del token y las políticas de la organización."
            }
            return text
        case .rateLimited(let details):
            var text = "GitHub indica que se alcanzó el límite de consultas (HTTP \(details.statusCode))."
            if let retryAfter = details.retryAfter {
                text += " Vuelve a intentarlo en \(retryAfter) s."
            } else if let reset = details.rateLimitReset {
                text += " El límite se restablece a las \(reset.formatted(date: .omitted, time: .shortened))."
            } else {
                text += " Espera un poco y vuelve a intentarlo."
            }
            return text
        case .server(let details):
            return "GitHub respondió con un error (HTTP \(details.statusCode)).\(details.githubSays)"
        }
    }
}
