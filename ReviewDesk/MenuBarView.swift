import AppKit
import SwiftUI

/// Icono de la barra de menús, con cuántas PR hay en «Para revisar».
struct MenuBarLabel: View {
    @ObservedObject var model: ReviewDeskModel

    var body: some View {
        let count = model.phase == .ready ? model.count(in: .candidates) ?? 0 : 0
        Image(systemName: "checklist")
            .accessibilityLabel("Review Desk")
        if count > 0 { Text("\(count)") }
    }
}

struct MenuBarMenu: View {
    @ObservedObject var model: ReviewDeskModel

    var body: some View {
        if model.phase == .ready {
            if let repository = model.repository { Text(repository.fullName) }
            ForEach(ReviewSection.allCases) { section in
                Button(model.count(in: section).map { "\(section.title): \($0)" } ?? section.title) {
                    model.section = section
                    MainWindow.show()
                }
            }
            Divider()
            if model.backgroundError != nil {
                Text("No se pudo actualizar")
            } else if let lastUpdated = model.lastUpdated {
                Text("Actualizado a las \(lastUpdated.formatted(date: .omitted, time: .shortened))")
            }
            Button("Actualizar") { Task { await model.refresh() } }
                .disabled(model.isBusy)
        } else {
            Button("Abrir Review Desk") { MainWindow.show() }
        }
        Divider()
        Button("Salir de Review Desk") { NSApp.terminate(nil) }
    }
}

/// La ventana de la app, para abrirla desde fuera de ella: el icono de la barra de
/// menús o una notificación.
@MainActor
enum MainWindow {
    static let id = "main"
    /// `openWindow` solo existe dentro de las vistas: la ventana lo deja aquí al aparecer.
    fileprivate static var open: () -> Void = {}

    /// Trae la ventana al frente o, si está cerrada, abre una.
    static func show() {
        NSApp.activate(ignoringOtherApps: true)
        // Una ventana minimizada no es visible, y por eso tampoco `canBecomeMain`.
        if let window = NSApp.windows.first(where: { $0.isMiniaturized || ($0.isVisible && $0.canBecomeMain) }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            open()
        }
    }
}

struct MainWindowOpener: ViewModifier {
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear { MainWindow.open = { openWindow(id: MainWindow.id) } }
    }
}
