import SwiftUI

/// «Mergeadas»: las PR mergeadas en una rama (por defecto `develop`) de
/// un autor (por defecto el usuario conectado), un apartado por mes de merge, del
/// más reciente al más antiguo. No se pide nada hasta abrir la pestaña: la fila
/// final carga 10 PR al hacerse visible, tanto la primera vez como al llegar al
/// final (scroll infinito).
struct ApprovedList: View {
    @EnvironmentObject private var model: ReviewDeskModel

    var body: some View {
        VStack(spacing: 0) {
            MergedScopeBar()
            Divider()
            PullRequestFilterBar(
                filter: $model.approvedFilter,
                authors: model.filterAuthors(for: .approved),
                milestones: model.filterMilestones(for: .approved),
                resultCount: model.items(for: .approved).count,
                defaultDraft: CandidateFilter.approvedDefault.draftFilter,
                defaultSort: CandidateFilter.approvedDefault.sortOrder,
                showsDraftFilter: false,
                // El autor se elige arriba y filtra en la búsqueda de GitHub.
                showsAuthorFilter: false,
                sortOrders: CandidateSortOrder.approvedOptions
            )
            Divider()
            PullRequestTableHeader(showsActionColumn: false, showsStateColumn: false, showsMergedBy: true)
            Divider()
            monthList
        }
    }

    private var monthList: some View {
        List {
            ForEach(model.approvedMonths, id: \.month) { month in
                Section(month.month.formatted(.dateTime.month(.wide).year())) {
                    ForEach(month.items) { item in
                        PullRequestRow(
                            item: item,
                            showStatusColumns: true,
                            showsStateColumn: false,
                            showsUpdatedDate: model.approvedFilter.sortOrder.usesUpdatedDate,
                            showsApprovalDate: model.approvedFilter.sortOrder.usesApprovalDate,
                            showsMergedBy: true
                        )
                    }
                }
            }
            footer
        }
    }

    @ViewBuilder
    private var footer: some View {
        if let error = model.mergedError {
            VStack(alignment: .leading, spacing: 6) {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                HStack {
                    Button("Reintentar") { model.requestMoreMerged() }
                    if let details = model.mergedErrorDetails {
                        ErrorDetailsButton(details: details)
                    }
                }
            }
            .padding(.vertical, 4)
        } else if model.hasMoreMerged && model.approvedFilter.narrowsApproved
                    && model.mergedLimit > 0 {
            // Filtrando, una tanda puede no añadir filas y el final seguiría a la
            // vista: se carga una vez por llegada, sin encadenar, para no recorrer
            // todo el historial de golpe. El botón cubre ese caso.
            VStack(spacing: 6) {
                if model.items(for: .approved).isEmpty {
                    Text("Ninguna de las PR cargadas coincide con los filtros")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if model.isLoadingMerged {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Cargando PR mergeadas…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Button("Cargar 10 más") { model.requestMoreMerged() }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .onAppear { model.requestMoreMerged() }
        } else if model.hasMoreMerged {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Cargando PR mergeadas en \(model.mergedBase)…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            // Se repite tras cada tanda mientras la fila siga visible, y tras
            // «Actualizar» (que reinicia la lista).
            .task(id: model.mergedTrigger) { model.requestMoreMerged() }
        } else {
            Text(model.mergedPulls.isEmpty
                ? (model.mergedAuthor == .all
                    ? "No hay PR mergeadas en \(model.mergedBase)"
                    : "No hay PR mergeadas en \(model.mergedBase) de este autor")
                : "No hay más PR mergeadas en \(model.mergedBase)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
    }
}

/// Rama base y autor de «Mergeadas». Los dos van en la búsqueda de
/// GitHub: cambiarlos vacía la lista y la vuelve a cargar.
private struct MergedScopeBar: View {
    @EnvironmentObject private var model: ReviewDeskModel

    var body: some View {
        HStack(spacing: 16) {
            Picker(selection: $model.mergedBase) {
                ForEach(model.mergedBranchOptions, id: \.self) { branch in
                    Text(branch).tag(branch)
                }
            } label: {
                Label("Mergeadas en", systemImage: "arrow.triangle.merge")
            }
            .pickerStyle(.menu)
            .fixedSize()
            .help("Rama en la que se mergearon las PR")

            Picker(selection: $model.mergedAuthor) {
                Text(model.currentLogin.map { "@\($0) (tú)" } ?? "Yo").tag(MergedAuthor.currentUser)
                Text("Todos").tag(MergedAuthor.all)
                if !model.mergedAuthorOptions.isEmpty {
                    Divider()
                    ForEach(model.mergedAuthorOptions, id: \.self) { login in
                        Text("@\(login)").tag(MergedAuthor.login(login))
                    }
                }
            } label: {
                Label("Autor", systemImage: "person")
            }
            .pickerStyle(.menu)
            .fixedSize()
            .help("Autor de las PR mergeadas")

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }
}
