import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: ReviewDeskModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Ajustes")
                    .font(.title2.bold())
                Spacer()
                Button("Cerrar") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            ConnectionForm(onConnected: { dismiss() })
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                AutoRefreshPicker()
                NoticeToggles()
            }
            Divider()
            ReviewRulesForm()
            Divider()
            ReviewRequestTemplateForm()
        }
        .padding(24)
        .frame(width: 520)
        .onDisappear { model.applyRules() }
    }
}

private struct AutoRefreshPicker: View {
    @AppStorage(SettingsKey.autoRefreshMinutes) private var minutes = AutoRefresh.defaultMinutes

    var body: some View {
        Picker("Actualizar automáticamente", selection: $minutes) {
            ForEach(AutoRefresh.options, id: \.self) { option in
                Text(option == 0 ? "Nunca" : "Cada \(option) minutos").tag(option)
            }
        }
        .fixedSize()
        .help("En segundo plano, sin bloquear la ventana. Mergeadas solo se actualiza con «Actualizar».")
    }
}

private struct NoticeToggles: View {
    @AppStorage(SettingsKey.showsMenuBarIcon) private var showsMenuBarIcon = true
    @AppStorage(SettingsKey.sendsNotifications) private var sendsNotifications = false
    @State private var isDenied = false

    var body: some View {
        HStack(spacing: 20) {
            Toggle("Icono en la barra de menús", isOn: $showsMenuBarIcon)
            Toggle("Avisar de novedades", isOn: $sendsNotifications)
                .help("Con cada actualización automática: PR nuevas para revisar, commits nuevos en las que ya revisaste y PR tuyas listas para mergear.")
        }
        .onChange(of: sendsNotifications) {
            guard sendsNotifications else { return }
            Task {
                isDenied = !(await Notifier.requestPermission())
                if isDenied { sendsNotifications = false }
            }
        }
        if isDenied {
            Text("macOS no permite los avisos de Review Desk. Actívalos en Ajustes del Sistema → Notificaciones.")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }
}

/// Reglas de «Para revisar» editables: autores ignorados y bloqueos por
/// etiqueta o título. Se aplican al cerrar Ajustes, sin volver a cargar.
private struct ReviewRulesForm: View {
    @AppStorage(SettingsKey.ignoredAuthors) private var ignoredAuthors = ReviewRules.defaultIgnoredAuthors
    @AppStorage(SettingsKey.blockingLabels) private var blockingLabels = ReviewRules.defaultBlockingLabels
    @AppStorage(SettingsKey.blockingTitleTerms) private var blockingTitleTerms = ReviewRules.defaultBlockingTitleTerms

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Reglas de «Para revisar»")
                .font(.headline)
            LabeledContent("Ocultar PR del autor:") {
                TextField("dependabot[bot], renovate[bot]", text: $ignoredAuthors)
            }
            LabeledContent("Ocultar PR con la etiqueta:") {
                TextField("blocked, wip, hold", text: $blockingLabels)
            }
            LabeledContent("Ocultar títulos que contengan:") {
                TextField("wip, do not merge", text: $blockingTitleTerms)
            }
            HStack {
                Text("Separados por comas; no distingue mayúsculas. Autor y etiqueta deben coincidir completos; en el título basta con que lo contenga.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Restaurar") {
                    ignoredAuthors = ReviewRules.defaultIgnoredAuthors
                    blockingLabels = ReviewRules.defaultBlockingLabels
                    blockingTitleTerms = ReviewRules.defaultBlockingTitleTerms
                }
            }
        }
        .textFieldStyle(.roundedBorder)
    }
}

private struct ReviewRequestTemplateForm: View {
    @AppStorage(SettingsKey.reviewRequestTemplate) private var template = ReviewRequestMessage.defaultTemplate

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Mensaje para pedir reviews")
                .font(.headline)
            TextEditor(text: $template)
                .font(.body)
                .frame(height: 100)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
            HStack {
                Text("\(ReviewRequestMessage.placeholder) se sustituye por los enlaces de tus PR (sin drafts). Si no lo pones, van al final.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Restaurar") { template = ReviewRequestMessage.defaultTemplate }
            }
        }
    }
}

/// Formulario compartido por la pantalla de arranque y Ajustes.
/// El token nuevo se comprueba con GitHub antes de guardarlo: si GitHub lo
/// rechaza, el token anterior del Llavero no se sustituye.
struct ConnectionForm: View {
    @EnvironmentObject private var model: ReviewDeskModel
    @AppStorage(SettingsKey.apiBaseURL) private var apiBaseURL = GitHubAPI.defaultBaseURL
    @AppStorage(SettingsKey.owner) private var owner = ""
    @AppStorage(SettingsKey.repository) private var repository = ""
    @State private var token = ""
    var onConnected: () -> Void = {}

    private var trimmedToken: String { token.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isAPIURLValid: Bool { GitHubAPI.baseURL(from: apiBaseURL) != nil }
    private var isConfigured: Bool {
        isAPIURLValid
            && !owner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !repository.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("URL de la API") {
                TextField(GitHubAPI.defaultBaseURL, text: $apiBaseURL)
            }
            .textFieldStyle(.roundedBorder)
            Text(isAPIURLValid
                 ? "GitHub.com: \(GitHubAPI.defaultBaseURL). GitHub Enterprise Server: https://<tu-servidor>/api/v3."
                 : "La URL debe empezar por https:// (p. ej. \(GitHubAPI.defaultBaseURL)).")
                .font(.caption)
                .foregroundStyle(isAPIURLValid ? Color.secondary : Color.red)
            HStack {
                TextField("Propietario u organización", text: $owner)
                Text("/")
                TextField("Repositorio", text: $repository)
            }
            .textFieldStyle(.roundedBorder)
            Text("Es el que se abre por defecto. Para ver otro, elígelo arriba en la barra lateral.")
                .font(.caption)
                .foregroundStyle(.secondary)
            SecureField(
                model.canUseStoredToken ? "Nuevo token (vacío: usar el guardado)" : "Token personal de GitHub",
                text: $token
            )
            .textFieldStyle(.roundedBorder)
            Text("Se aceptan tokens fine-grained y clásicos. Recomendado: fine-grained con Pull requests, Checks y Commit statuses en Read (y Members: Read de la organización para ver las reviews pedidas a tus equipos). Un token clásico con scope repo también permite escritura y acceso a otros repositorios, aunque esta app solo realiza lecturas. La organización puede requerir aprobación o SSO.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let details = model.errorDetails {
                    ErrorDetailsButton(details: details)
                }
            } else if let notice = model.notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Eliminar token", role: .destructive) {
                    model.deleteToken()
                }
                .disabled(!model.hasStoredToken || model.isBusy)
                Spacer()
                if model.isBusy {
                    ProgressView().controlSize(.small)
                }
                Button(trimmedToken.isEmpty ? "Conectar" : "Guardar y conectar") {
                    let input = token
                    Task {
                        let connected = input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? await model.retry()
                            : await model.connect(token: input)
                        if connected {
                            token = ""
                            onConnected()
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isBusy || !isConfigured || (trimmedToken.isEmpty && !model.canUseStoredToken))
            }
        }
    }
}
