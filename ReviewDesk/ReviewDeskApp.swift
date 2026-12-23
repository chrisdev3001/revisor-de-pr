import AppKit
import SwiftUI

@main
struct ReviewDeskApp: App {
    @StateObject private var model = ReviewDeskModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 960, minHeight: 540)
                .background(MaximizedAtLaunch())
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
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
