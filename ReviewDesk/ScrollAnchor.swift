import AppKit
import Combine
import SwiftUI

/// Mantiene a la vista la misma fila cuando una actualización automática añade o
/// quita PR por encima: `List` conserva los píxeles, no el contenido. Va en el
/// `background` de la lista. Con la lista arriba del todo no hace nada.
struct ScrollAnchor: NSViewRepresentable {
    /// Identificador de cada fila de la tabla, en orden y con las cabeceras.
    let rowIDs: [String]
    /// Avisa justo antes de cambiar los datos.
    let willChange: AnyPublisher<Void, Never>

    func makeNSView(context: Context) -> AnchorView { AnchorView(willChange: willChange) }
    func updateNSView(_ nsView: AnchorView, context: Context) { nsView.rowIDs = rowIDs }

    final class AnchorView: NSView {
        var rowIDs: [String] = []
        private var subscription: AnyCancellable?

        init(willChange: AnyPublisher<Void, Never>) {
            super.init(frame: .zero)
            subscription = willChange.sink { [weak self] in self?.keepPosition() }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("No se usa desde un nib") }

        /// La fila que ocupará el lugar de `row`: la misma o, si ya no está, la
        /// siguiente que quede.
        static func destination(of row: Int, in old: [String], new: [String]) -> Int? {
            guard old.indices.contains(row) else { return nil }
            let positions = Dictionary(zip(new, new.indices), uniquingKeysWith: { first, _ in first })
            return old[row...].lazy.compactMap { positions[$0] }.first
        }

        private func keepPosition() {
            guard let table = nearestTable(), let scrollView = table.enclosingScrollView,
                  // Si las filas no son las que se esperan, mejor no tocar nada.
                  table.numberOfRows == rowIDs.count else { return }
            let top = scrollView.contentView.bounds.minY
            guard top > -scrollView.contentInsets.top + 1 else { return }
            let row = table.rows(in: table.visibleRect).location
            let offset = top - table.rect(ofRow: row).minY
            let old = rowIDs
            DispatchQueue.main.async { [weak self, weak table, weak scrollView] in
                guard let self, let table, let scrollView,
                      table.numberOfRows == self.rowIDs.count,
                      let target = Self.destination(of: row, in: old, new: self.rowIDs) else { return }
                // Dos veces: la altura de las filas que no se han pintado es una estimación.
                for _ in 0..<2 {
                    let y = table.rect(ofRow: target).minY + offset
                    scrollView.contentView.scroll(to: CGPoint(x: scrollView.contentView.bounds.minX, y: y))
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                    table.layoutSubtreeIfNeeded()
                }
            }
        }

        /// La tabla de la lista a la que acompaña, y no la de la barra lateral.
        private func nearestTable() -> NSTableView? {
            var ancestor = superview
            while let view = ancestor {
                if let table = Self.table(in: view) { return table }
                ancestor = view.superview
            }
            return nil
        }

        private static func table(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            return view.subviews.lazy.compactMap(table(in:)).first
        }
    }
}
