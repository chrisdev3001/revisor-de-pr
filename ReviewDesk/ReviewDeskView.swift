import AppKit
import SwiftUI

struct ReviewDeskView: View {
    @EnvironmentObject private var model: ReviewDeskModel
    private var selection: ReviewSection { model.section }

    var body: some View {
        NavigationSplitView {
            List(ReviewSection.allCases, selection: $model.section) { section in
                Label(section.title, systemImage: section.icon)
                    // Con 0 no se muestra.
                    .badge(model.count(in: section) ?? 0)
                    .tag(section)
            }
            .navigationTitle("Review Desk")
            // Para que el número no corte los títulos.
            .navigationSplitViewColumnWidth(min: 180, ideal: 190)
            .safeAreaInset(edge: .top, spacing: 0) { RepositoryPicker() }
            .safeAreaInset(edge: .bottom) { UpdateStatus() }
        } detail: {
            VStack(spacing: 0) {
                if model.hasFailedToLoad {
                    LoadFailure()
                } else {
                    sectionContent
                }
            }
            .safeAreaInset(edge: .top) {
                if !model.isLoading, let error = model.errorMessage, !model.pullRequests.isEmpty {
                    HStack(spacing: 8) {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let details = model.errorDetails {
                            ErrorDetailsButton(details: details)
                        }
                    }
                        .padding(8)
                        .background(.yellow.opacity(0.15))
                }
            }
            .navigationTitle(selection.title)
            .navigationSubtitle(model.repository?.fullName ?? "")
            .toolbar {
                ToolbarItemGroup {
                    if selection == .mine {
                        CopyReviewRequestButton(items: model.items(for: .mine))
                    }
                    Button {
                        model.isShowingSettings = true
                    } label: {
                        Label("Ajustes", systemImage: "gearshape")
                    }
                    .disabled(model.isLoading)
                    Button {
                        Task { await model.refresh() }
                    } label: {
                        Label("Actualizar", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.isLoading)
                }
            }
        }
        .overlay {
            // Aparece en cuanto se pulsa «Actualizar», antes de que llegue el
            // primer lote, y bloquea toda la ventana mientras dura la carga.
            if model.isLoading {
                RefreshingOverlay()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.isLoading)
        .sheet(isPresented: $model.isShowingSettings) {
            SettingsView()
                .environmentObject(model)
        }
    }

    @ViewBuilder
    private var sectionContent: some View {
        let items = model.items(for: selection)
        if selection == .approved {
            ApprovedList()
        } else {
            let isCandidates = selection == .candidates
            let isMine = selection == .mine
            let filterBinding = isCandidates ? $model.candidateFilter
                : isMine ? $model.mineFilter : $model.commentedFilter
            let currentFilter = filterBinding.wrappedValue
            let defaultDraft: DraftFilter = isCandidates ? .readyOnly : .all
            let defaultSort: CandidateSortOrder = isCandidates ? .createdOldestFirst : .createdNewestFirst
            let hasActiveFilters = currentFilter.hasActiveFilters(
                defaultDraft: defaultDraft,
                defaultSort: defaultSort
            )

            VStack(spacing: 0) {
                PullRequestFilterBar(
                    filter: filterBinding,
                    authors: model.filterAuthors(for: selection),
                    milestones: model.filterMilestones(for: selection),
                    resultCount: items.count,
                    defaultDraft: defaultDraft,
                    defaultSort: defaultSort,
                    lostApprovalCount: selection == .commented
                        ? currentFilter.lostApprovalCount(in: model.pullRequests)
                        : nil,
                    myTurnCount: selection == .commented
                        ? currentFilter.myTurnCount(in: model.pullRequests)
                        : nil,
                    hiddenSummary: isCandidates ? currentFilter.hiddenSummary(in: model.pullRequests) : nil,
                    showsAuthorFilter: !isMine,
                    sortOrders: isCandidates ? CandidateSortOrder.candidateOptions : CandidateSortOrder.openOptions
                )
                Divider()
                if items.isEmpty {
                    if hasActiveFilters {
                        ContentUnavailableView {
                            Label("No hay PR que coincidan con los filtros", systemImage: "line.3.horizontal.decrease.circle")
                        } description: {
                            Text("Prueba a cambiar o limpiar los filtros activos.")
                        } actions: {
                            Button("Limpiar filtros") {
                                filterBinding.wrappedValue = CandidateFilter(
                                    draftFilter: defaultDraft,
                                    sortOrder: defaultSort
                                )
                            }
                        }
                    } else {
                        ContentUnavailableView(
                            "No hay PR que mostrar",
                            systemImage: "checkmark.circle",
                            description: Text(model.lastUpdated.map {
                                "Última actualización: \($0.formatted(date: .omitted, time: .shortened))"
                            } ?? "Actualiza para consultar GitHub.")
                        )
                    }
                } else {
                    let showStatusColumns = !isCandidates
                    let showsUpdated = currentFilter.sortOrder.usesUpdatedDate
                    if showStatusColumns {
                        PullRequestTableHeader(showsActionColumn: !isMine, showsApprovers: isMine)
                        Divider()
                    }
                    if selection == .commented
                        && (currentFilter.prioritizeLostApproval || currentFilter.prioritizeMyTurn) {
                        let groups = Dictionary(grouping: items, by: currentFilter.commentedGroup)
                        List {
                            ForEach(CommentedGroup.allCases) { group in
                                if let groupItems = groups[group] {
                                    Section {
                                        ForEach(groupItems) { item in
                                            PullRequestRow(
                                                item: item,
                                                showStatusColumns: true,
                                                showsUpdatedDate: showsUpdated,
                                                showsActionColumn: true
                                            )
                                        }
                                    } header: {
                                        HStack(spacing: 6) {
                                            Text(group.title)
                                            Text("(\(groupItems.count))")
                                                .foregroundStyle(.tertiary)
                                        }
                                        .font(.caption.weight(.semibold))
                                    }
                                }
                            }
                        }
                        .background(ScrollAnchor(
                            rowIDs: CommentedGroup.allCases.flatMap { group in
                                groups[group].map { ["\(group)"] + $0.map { "\($0.id)" } } ?? []
                            },
                            willChange: model.backgroundWillChange.eraseToAnyPublisher()
                        ))
                    } else {
                        List(items) { item in
                            PullRequestRow(
                                item: item,
                                showStatusColumns: showStatusColumns,
                                showsUpdatedDate: showsUpdated,
                                // Una PR propia no se puede aprobar.
                                showsActionColumn: !isMine,
                                showsApprovers: isMine,
                                highlightsVisited: isCandidates
                            )
                        }
                        .background(ScrollAnchor(
                            rowIDs: items.map { "\($0.id)" },
                            willChange: model.backgroundWillChange.eraseToAnyPublisher()
                        ))
                    }
                }
            }
            // Ancla filtros y tabla arriba aunque no haya filas que llenen la altura.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

/// El repositorio elegido no se pudo cargar: se puede reintentar o elegir otro.
private struct LoadFailure: View {
    @EnvironmentObject private var model: ReviewDeskModel

    var body: some View {
        ContentUnavailableView {
            Label("No se pudo cargar \(model.repository?.fullName ?? "el repositorio")", systemImage: "exclamationmark.triangle")
        } description: {
            Text(model.errorMessage ?? "")
                .textSelection(.enabled)
        } actions: {
            Button("Reintentar") { Task { await model.refresh() } }
            if let details = model.errorDetails {
                ErrorDetailsButton(details: details)
            }
        }
    }
}

/// Al pie de la barra lateral: cuándo se actualizó y cómo va la automática.
private struct UpdateStatus: View {
    @EnvironmentObject private var model: ReviewDeskModel

    var body: some View {
        HStack(spacing: 6) {
            if model.isRefreshingInBackground {
                ProgressView().controlSize(.mini)
                Text("Actualizando…")
            } else if let error = model.backgroundError {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                Text("No se pudo actualizar")
                    .help("Se muestran los datos de antes. \(error)")
            } else if let lastUpdated = model.lastUpdated {
                Text("Actualizado a las \(lastUpdated.formatted(date: .omitted, time: .shortened))")
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

/// Abre el detalle técnico de un error, con opción de copiarlo para depurar.
struct ErrorDetailsButton: View {
    let details: String
    @State private var isPresented = false

    var body: some View {
        Button("Mostrar detalles") { isPresented = true }
            .controlSize(.small)
            .sheet(isPresented: $isPresented) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Detalles del error")
                        .font(.headline)
                    ScrollView {
                        Text(details)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack {
                        Button("Copiar") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(details, forType: .string)
                        }
                        Spacer()
                        Button("Cerrar") { isPresented = false }
                            .keyboardShortcut(.cancelAction)
                    }
                }
                .padding(20)
                .frame(width: 620, height: 420)
            }
    }
}

/// Oscurece la ventana mientras se refresca y muestra en el centro una tarjeta
/// con el spinner y el progreso. Bloquea los clics en toda la app.
private struct RefreshingOverlay: View {
    @EnvironmentObject private var model: ReviewDeskModel

    var body: some View {
        ZStack {
            Color.black.opacity(0.35)
            LoadingCard(
                title: model.loadingTitle,
                detail: model.progressText,
                progress: model.progress
            )
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.separator))
            .shadow(color: .black.opacity(0.2), radius: 16, y: 6)
        }
        .contentShape(Rectangle())
        .onTapGesture {}
    }
}

/// Spinner grande con un título, el paso actual y, cuando se conoce el total,
/// una barra de progreso.
struct LoadingCard: View {
    let title: String
    let detail: String
    let progress: (done: Int, total: Int)?

    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text(title)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if let progress, progress.total > 0 {
                ProgressView(value: Double(min(progress.done, progress.total)),
                             total: Double(progress.total))
                    .progressViewStyle(.linear)
                    .frame(width: 220)
            }
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 26)
        .frame(minWidth: 320)
        .accessibilityElement(children: .combine)
    }
}

enum ReviewSection: String, CaseIterable, Identifiable {
    case mine
    case commented
    case candidates
    case approved

    var id: String { rawValue }
    var title: String {
        switch self {
        case .commented: "Comentadas"
        case .mine: "Mis PR"
        case .candidates: "Para revisar"
        case .approved: "Mergeadas"
        }
    }
    var icon: String {
        switch self {
        case .commented: "text.bubble"
        case .mine: "person"
        case .candidates: "tray"
        case .approved: "checkmark.seal"
        }
    }
    /// ⌘1 a ⌘4, en el orden de la barra lateral.
    var shortcut: KeyEquivalent {
        switch self {
        case .mine: "1"
        case .commented: "2"
        case .candidates: "3"
        case .approved: "4"
        }
    }
}
