import SwiftUI

/// Un repositorio de GitHub. Como GitHub, no distingue mayúsculas.
struct RepositoryName: Identifiable, Equatable {
    let owner: String
    let name: String

    var fullName: String { "\(owner)/\(name)" }
    var id: String { fullName.lowercased() }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }

    /// Lo que ofrece el selector: primero el de Ajustes y el que se está viendo, aunque
    /// GitHub no los liste, y después los demás, sin repetir.
    static func options(first: [RepositoryName?], others: [RepositoryName], matching search: String) -> [RepositoryName] {
        var seen: Set<String> = []
        let search = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return (first.compactMap { $0 } + others).filter {
            seen.insert($0.id).inserted && (search.isEmpty || $0.fullName.localizedCaseInsensitiveContains(search))
        }
    }
}

/// Repositorio que se está viendo, en lo alto de la barra lateral. Al pulsarlo se elige otro.
struct RepositoryPicker: View {
    @EnvironmentObject private var model: ReviewDeskModel
    @State private var isPresented = false

    var body: some View {
        Button { isPresented = true } label: {
            HStack(spacing: 6) {
                Image(systemName: "book.closed")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.repository?.name ?? "Repositorio")
                        .fontWeight(.semibold)
                    Text(model.repository?.owner ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .disabled(model.isBusy)
        .help("Cambiar de repositorio")
        .accessibilityLabel("Repositorio: \(model.repository?.fullName ?? "ninguno")")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            RepositoryList(isPresented: $isPresented)
                .environmentObject(model)
        }
    }
}

private struct RepositoryList: View {
    @EnvironmentObject private var model: ReviewDeskModel
    @Binding var isPresented: Bool
    @State private var search = ""

    var body: some View {
        let configured = model.configuredRepository
        let options = RepositoryName.options(
            first: [configured, model.repository], others: model.repositories, matching: search
        )
        VStack(spacing: 0) {
            TextField("Buscar repositorio", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(10)
            Divider()
            List(options) { option in
                Button {
                    isPresented = false
                    Task { await model.selectRepository(option) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark")
                            .opacity(option == model.repository ? 1 : 0)
                        Text(option.fullName)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(option.fullName)
                        Spacer(minLength: 0)
                        if option == configured {
                            Text("Por defecto")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(option == model.repository ? .isSelected : [])
            }
            .overlay {
                if options.isEmpty, !model.isLoadingRepositories {
                    Text("Ningún repositorio coincide")
                        .foregroundStyle(.secondary)
                }
            }
            Divider()
            footer
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(10)
        }
        .frame(width: 340, height: 380)
        .task { await model.loadRepositories() }
    }

    @ViewBuilder
    private var footer: some View {
        if model.isLoadingRepositories {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Buscando tus repositorios…")
                Spacer(minLength: 0)
            }
        } else if let error = model.repositoriesError {
            HStack {
                Text(error)
                    .lineLimit(3)
                    .help(error)
                Spacer(minLength: 0)
                Button("Reintentar") { Task { await model.loadRepositories() } }
                    .controlSize(.small)
            }
        } else {
            Text("Solo aparecen los repositorios a los que llega tu token.")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
