import AppKit
import SwiftUI

@main
struct ReviewDeskApp: App {
    @StateObject private var model: ReviewDeskModel
    @AppStorage(SettingsKey.showsMenuBarIcon) private var showsMenuBarIcon = true

    init() {
        let model = ReviewDeskModel()
        _model = StateObject(wrappedValue: model)
        // Los tests corren dentro de la app: sin notificaciones.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        model.notify = { Notifier.shared.post($0) }
        Notifier.shared.start { kind in
            model.section = kind.section
            MainWindow.show()
        }
    }

    var body: some Scene {
        WindowGroup(id: MainWindow.id) {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 960, minHeight: 540)
                .background(MaximizedAtLaunch())
                .modifier(MainWindowOpener())
                // Aquí y no en `RootView`: su `Group` los repetiría en cada cambio de fase.
                .onAppear { model.isWindowOpen = true }
                .onDisappear {
                    model.isWindowOpen = false
                    // Sin la vista ya no llega el `onChange` de abajo.
                    updateMenuShortcuts()
                }
                .onChange(of: model.allowsCommands) { updateMenuShortcuts() }
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
            ReviewDeskCommands(model: model)
        }
        MenuBarExtra(isInserted: $showsMenuBarIcon) {
            MenuBarMenu(model: model)
        } label: {
            MenuBarLabel(model: model)
        }
    }
}

/// SwiftUI no refresca los menús hasta que se abren, y un atajo recién activado no
/// respondería. En el siguiente ciclo, cuando `Commands` ya tiene el estado nuevo.
@MainActor
private func updateMenuShortcuts() {
    DispatchQueue.main.async {
        for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] {
            menu.delegate?.menuNeedsUpdate?(menu)
        }
    }
}

/// Atajos en la barra de menús, desactivados mientras no apliquen: con la
/// ventana cerrada, sin conexión, durante una carga o con Ajustes abierto.
private struct ReviewDeskCommands: Commands {
    @ObservedObject var model: ReviewDeskModel

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Ajustes…") { model.isShowingSettings = true }
                .keyboardShortcut(",")
                .disabled(!model.allowsCommands)
        }
        CommandMenu("Pull requests") {
            Button("Actualizar") { Task { await model.refresh() } }
                .keyboardShortcut("r")
                .disabled(!model.allowsCommands)
            Divider()
            ForEach(ReviewSection.allCases) { section in
                Button(section.title) { model.section = section }
                    .keyboardShortcut(section.shortcut)
                    .disabled(!model.allowsCommands)
            }
        }
    }
}

/// Al abrir la app, la ventana ocupa todo el alto y ancho disponibles (sin tapar la
/// barra de menús ni el Dock). Solo una vez: después se puede redimensionar.
private struct MaximizedAtLaunch: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowObserver() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowObserver: NSView {
        private static var isDone = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Los tests corren dentro de la app: no deben cambiar la ventana.
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
                  let window, !Self.isDone else { return }
            Self.isDone = true
            // En el siguiente ciclo, cuando SwiftUI ya ha aplicado su tamaño inicial.
            // macOS puede haberla restaurado en pantalla completa: ahí no se toca.
            DispatchQueue.main.async {
                guard !window.styleMask.contains(.fullScreen),
                      let screen = window.screen ?? NSScreen.main else { return }
                window.setFrame(screen.visibleFrame, display: true)
            }
        }
    }
}

/// Arranque: sin token (o rechazado) → pantalla de conexión; cargando → spinner; listo → app.
struct RootView: View {
    @EnvironmentObject private var model: ReviewDeskModel

    var body: some View {
        Group {
            switch model.phase {
            case .starting:
                ProgressView("Abriendo Review Desk…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .setup:
                VStack(alignment: .leading, spacing: 16) {
                    Text("Conecta Review Desk con GitHub")
                        .font(.title2.bold())
                    ConnectionForm()
                }
                .padding(32)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loading:
                LoadingCard(
                    title: model.loadingTitle,
                    detail: model.progressText,
                    progress: model.progress
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready:
                ReviewDeskView()
            }
        }
        .task { await model.start() }
    }
}
