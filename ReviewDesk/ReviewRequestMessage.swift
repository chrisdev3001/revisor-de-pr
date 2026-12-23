import AppKit
import SwiftUI

/// Copia el mensaje para pedir reviews con las PR listadas que no están en draft.
struct CopyReviewRequestButton: View {
    @AppStorage(SettingsKey.reviewRequestTemplate) private var template = ReviewRequestMessage.defaultTemplate
    @State private var copies = 0
    @State private var showsCopied = false
    let items: [PullRequestItem]

    var body: some View {
        let urls = ReviewRequestMessage.urls(from: items)
        Button {
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.setString(
                ReviewRequestMessage.text(template: template, urls: urls), forType: .string
            ) else { return }
            copies += 1
        } label: {
            Label(showsCopied ? "Copiado" : "Copiar mensaje",
                  systemImage: showsCopied ? "checkmark" : "doc.on.clipboard")
                .labelStyle(.titleAndIcon)
        }
        .disabled(urls.isEmpty)
        .help(urls.isEmpty
            ? "No hay PR listas para revisar en esta lista"
            : "Copiar el mensaje para pedir reviews por Teams (PR de la lista, sin drafts)")
        .task(id: copies) {
            guard copies > 0 else { return }
            showsCopied = true
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { showsCopied = false }
        }
    }
}

/// Mensaje para avisar al equipo de mis PR listas para revisar.
enum ReviewRequestMessage {
    static let placeholder = "{{prs}}"
    static let defaultTemplate = """
    ¡Hola equipo! 👋

    Si tenéis un hueco, ¿me echáis una mano revisando alguna de estas PR? Con una revisión con IA es suficiente: ya las he probado a fondo, así que no hace falta que las probéis a mano 🙏

    {{prs}}

    ¡Gracias! 🙌
    """

    static func urls(from items: [PullRequestItem]) -> [URL] {
        items.filter { !$0.pullRequest.draft }.map(\.pullRequest.htmlUrl)
    }

    /// Si la plantilla no tiene `{{prs}}`, los enlaces van al final.
    static func text(template: String, urls: [URL]) -> String {
        let links = urls.map(\.absoluteString).joined(separator: "\n")
        guard template.contains(placeholder) else { return template + "\n\n" + links }
        return template.replacingOccurrences(of: placeholder, with: links)
    }
}
