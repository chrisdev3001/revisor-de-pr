import AppKit
import Security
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

struct ReviewDeskView: View {
    @EnvironmentObject private var model: ReviewDeskModel
    @State private var selection = ReviewSection.candidates
    @State private var showingSettings = false

    var body: some View {
        NavigationSplitView {
            List(ReviewSection.allCases, selection: $selection) { section in
                Label(section.title, systemImage: section.icon)
                    .tag(section)
            }
            .navigationTitle("Review Desk")
        } detail: {
            VStack(spacing: 0) {
                sectionContent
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
            .toolbar {
                ToolbarItemGroup {
                    if selection == .mine {
                        CopyReviewRequestButton(items: model.items(for: .mine))
                    }
                    Button {
                        showingSettings = true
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
        .sheet(isPresented: $showingSettings) {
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
                    showsAuthorFilter: !isMine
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
                    if selection == .commented && currentFilter.prioritizeLostApproval {
                        let lost = items.filter(\.hasLostMyApproval)
                        let others = items.filter { !$0.hasLostMyApproval }
                        List {
                            if !lost.isEmpty {
                                Section {
                                    ForEach(lost) { item in
                                        PullRequestRow(
                                            item: item,
                                            showStatusColumns: true,
                                            showsUpdatedDate: showsUpdated,
                                            showsActionColumn: true
                                        )
                                    }
                                } header: {
                                    HStack(spacing: 6) {
                                        Text("Approve perdido")
                                        Text("(\(lost.count))")
                                            .foregroundStyle(.tertiary)
                                    }
                                    .font(.caption.weight(.semibold))
                                }
                            }
                            if !others.isEmpty {
                                Section {
                                    ForEach(others) { item in
                                        PullRequestRow(
                                            item: item,
                                            showStatusColumns: true,
                                            showsUpdatedDate: showsUpdated,
                                            showsActionColumn: true
                                        )
                                    }
                                } header: {
                                    HStack(spacing: 6) {
                                        Text("Resto comentadas")
                                        Text("(\(others.count))")
                                            .foregroundStyle(.tertiary)
                                    }
                                    .font(.caption.weight(.semibold))
                                }
                            }
                        }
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
                    }
                }
            }
            // Ancla filtros y tabla arriba aunque no haya filas que llenen la altura.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

/// Abre el detalle técnico de un error, con opción de copiarlo para depurar.
private struct ErrorDetailsButton: View {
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
private struct LoadingCard: View {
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
}

/// «Mergeadas»: las PR mergeadas en una rama (por defecto `develop`) de
/// un autor (por defecto el usuario conectado), un apartado por mes de merge, del
/// más reciente al más antiguo. No se pide nada hasta abrir la pestaña: la fila
/// final carga 10 PR al hacerse visible, tanto la primera vez como al llegar al
/// final (scroll infinito).
private struct ApprovedList: View {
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

/// Copia el mensaje para pedir reviews con las PR listadas que no están en draft.
private struct CopyReviewRequestButton: View {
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

private struct FilterChipLabel: View {
    let icon: String
    let title: String
    let isActive: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption)
            Text(title)
                .font(.callout)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .foregroundStyle(isActive ? Color.accentColor : Color.primary)
        .background(
            isActive ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    isActive ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.12),
                    lineWidth: 1
                )
        )
    }
}

private struct PullRequestFilterBar: View {
    @Binding var filter: CandidateFilter
    let authors: [String]
    let milestones: [String]
    let resultCount: Int
    let defaultDraft: DraftFilter
    let defaultSort: CandidateSortOrder
    var lostApprovalCount: Int?
    /// «Aprobadas» lo oculta: una PR mergeada nunca está en draft.
    var showsDraftFilter = true
    /// «Mis PR» lo oculta: todas son del mismo autor.
    var showsAuthorFilter = true
    var sortOrders = CandidateSortOrder.openOptions

    private var authorLabel: String {
        filter.author.map { "@\($0)" } ?? "Autor: Todos"
    }

    private var milestoneLabel: String {
        switch filter.milestone {
        case .all: "Milestone: Todos"
        case .none: "Sin milestone"
        case .titled(let title): title
        }
    }

    private var hasActiveFilters: Bool {
        filter.hasActiveFilters(defaultDraft: defaultDraft, defaultSort: defaultSort)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Image(systemName: "text.magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Título contiene…", text: $filter.titlePrefix)
                        .textFieldStyle(.plain)
                        .frame(width: 140)
                    if !filter.titlePrefix.isEmpty {
                        Button {
                            filter.titlePrefix = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.quaternary.opacity(0.5), in: Capsule())
                .help("Mostrar solo PR cuyo título contenga este texto en cualquier parte (p. ej. «[PROJ-»); no distingue mayúsculas")

                if showsDraftFilter {
                    Picker("Estado", selection: $filter.draftFilter) {
                        ForEach(DraftFilter.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)
                    .help("Filtrar por PR abiertas listas para revisar o en borrador (Draft)")
                }

                if showsAuthorFilter {
                Menu {
                    Button {
                        filter.author = nil
                    } label: {
                        if filter.author == nil {
                            Label("Todos", systemImage: "checkmark")
                        } else {
                            Text("Todos")
                        }
                    }
                    if !authors.isEmpty {
                        Divider()
                        ForEach(authors, id: \.self) { login in
                            Button {
                                filter.author = login
                            } label: {
                                if filter.author?.caseInsensitiveCompare(login) == .orderedSame {
                                    Label("@\(login)", systemImage: "checkmark")
                                } else {
                                    Text("@\(login)")
                                }
                            }
                        }
                    }
                } label: {
                    FilterChipLabel(
                        icon: "person",
                        title: authorLabel,
                        isActive: filter.author != nil
                    )
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .help("Filtrar por autor de la PR")
                }

                Menu {
                    Button {
                        filter.milestone = .all
                    } label: {
                        if filter.milestone == .all {
                            Label("Todos", systemImage: "checkmark")
                        } else {
                            Text("Todos")
                        }
                    }
                    Button {
                        filter.milestone = .none
                    } label: {
                        if filter.milestone == .none {
                            Label("Sin milestone", systemImage: "checkmark")
                        } else {
                            Text("Sin milestone")
                        }
                    }
                    if !milestones.isEmpty {
                        Divider()
                        ForEach(milestones, id: \.self) { title in
                            Button {
                                filter.milestone = .titled(title)
                            } label: {
                                if filter.milestone == .titled(title) {
                                    Label(title, systemImage: "checkmark")
                                } else {
                                    Text(title)
                                }
                            }
                        }
                    }
                } label: {
                    FilterChipLabel(
                        icon: "flag",
                        title: milestoneLabel,
                        isActive: filter.milestone != .all
                    )
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .help("Filtrar por milestone")

                Spacer(minLength: 8)

                Menu {
                    ForEach(sortOrders) { order in
                        Button {
                            filter.sortOrder = order
                        } label: {
                            if filter.sortOrder == order {
                                Label(order.title, systemImage: "checkmark")
                            } else {
                                Text(order.title)
                            }
                        }
                    }
                } label: {
                    FilterChipLabel(
                        icon: "arrow.up.arrow.down",
                        title: filter.sortOrder.title,
                        isActive: filter.sortOrder != defaultSort
                    )
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .help("Ordenar la lista por fecha de creación o actualización")
            }

            HStack(spacing: 10) {
                if let lostApprovalCount {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.badge.xmark")
                            .font(.caption)
                            .foregroundStyle(.orange)

                        Text("Approve perdido primero")
                            .font(.callout)

                        Text("\(lostApprovalCount)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                filter.prioritizeLostApproval
                                    ? Color.accentColor.opacity(0.2)
                                    : Color.primary.opacity(0.08),
                                in: Capsule()
                            )
                            .foregroundStyle(filter.prioritizeLostApproval ? Color.accentColor : .secondary)

                        Toggle("", isOn: $filter.prioritizeLostApproval)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .controlSize(.small)
                    }
                    .help("Muestra primero las PR que han perdido tu aprobación")
                }

                Spacer()

                if hasActiveFilters {
                    Button {
                        filter = CandidateFilter(draftFilter: defaultDraft, sortOrder: defaultSort)
                    } label: {
                        Label("Limpiar filtros", systemImage: "xmark.circle")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }

                Text("\(resultCount) PR")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

enum PullRequestReviewURL {
    static func submitReviewURL(for pullRequestUrl: URL) -> URL {
        guard var components = URLComponents(url: pullRequestUrl, resolvingAgainstBaseURL: false) else {
            return pullRequestUrl
        }
        let basePath = components.path.hasSuffix("/")
            ? String(components.path.dropLast())
            : components.path
        components.path = basePath.hasSuffix("/files") ? basePath : "\(basePath)/files"
        components.fragment = "submit-review"
        return components.url ?? pullRequestUrl
    }
}

private struct PullRequestTableHeader: View {
    /// «Approve» con mi aprobación y el botón «Aprobar» juntos.
    var showsActionColumn = true
    /// «Estado»: CI y conflictos.
    var showsStateColumn = true
    /// En «Mis PR» la columna lista quién ha aprobado, y es más ancha.
    var showsApprovers = false
    /// En «Mergeadas»: quién mergeó la PR y si la aprobé.
    var showsMergedBy = false

    var body: some View {
        HStack(spacing: 12) {
            Text("Pull Request")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Comentarios")
                .frame(width: PullRequestRow.commentsWidth, alignment: .leading)
            if showsStateColumn {
                Text("Estado")
                    .frame(width: PullRequestRow.stateWidth, alignment: .leading)
            }
            if showsApprovers {
                Text("Approve")
                    .frame(width: ApproversView.width, alignment: .center)
            }
            if showsMergedBy {
                Text("Merge")
                    .frame(width: PullRequestRow.mergedByWidth, alignment: .leading)
            }
            if showsActionColumn {
                Text("Approve")
                    .frame(width: PullRequestRow.actionWidth, alignment: .center)
            }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

private struct PullRequestRow: View {
    @EnvironmentObject private var model: ReviewDeskModel
    let item: PullRequestItem
    var showStatusColumns: Bool = false
    /// «Estado» (CI y conflictos), junto con las demás columnas; «Mergeadas» la oculta.
    var showsStateColumn: Bool = true
    var showsUpdatedDate: Bool = false
    /// En «Mergeadas», la fecha de merge mientras se ordene por ella.
    var showsApprovalDate: Bool = false
    /// Mi approve y la acción juntos: «Tiene tu approve», o el botón «Aprobar».
    var showsActionColumn: Bool = false
    /// En «Mis PR»: cuántos approves tiene la PR y de quién, en vez del mío.
    var showsApprovers: Bool = false
    /// En «Mergeadas»: columna con quién mergeó la PR y si la aprobé.
    var showsMergedBy: Bool = false
    var highlightsVisited: Bool = false

    static let mergedByWidth: CGFloat = 160
    static let actionWidth: CGFloat = 124
    static let commentsWidth: CGFloat = 250
    static let stateWidth: CGFloat = 160

    private var isVisited: Bool {
        highlightsVisited && model.visitedPullRequests.contains(item.pullRequest.htmlUrl.absoluteString)
    }

    private var displayedDateText: String {
        if showStatusColumns && !showsApprovalDate {
            if showsUpdatedDate {
                let updated = item.pullRequest.updatedAt ?? item.pullRequest.createdAt
                return "Act. \(updated.formatted(date: .abbreviated, time: .omitted))"
            }
            return item.pullRequest.createdAt.formatted(date: .abbreviated, time: .omitted)
        }
        return item.date.formatted(date: .abbreviated, time: .omitted)
    }

    private var findingsHelpText: String {
        guard let findings = item.findings else {
            return "Sin hallazgos en hilos de review"
        }
        if findings.isAllResolved {
            return "Todos los hallazgos están resueltos o respondidos"
        }
        return "\(findings.resolved) de \(findings.total) hallazgos resueltos o respondidos"
    }

    private var myCommentsHelpText: String {
        guard let mine = item.myComments else {
            return "Sin comentarios tuyos en hilos de review"
        }
        return "\(mine.resolved) de \(mine.total) comentarios tuyos aplicados (hilo resuelto o respondido)"
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Button {
                model.markVisited(item.pullRequest.htmlUrl)
                NSWorkspace.shared.open(item.pullRequest.htmlUrl)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.pullRequest.title)
                            .font(.headline)
                            .lineLimit(2)
                        if item.pullRequest.draft {
                            Text("Draft")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.secondary.opacity(0.18), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("#\(item.pullRequest.number)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 10) {
                        Text(item.repository)
                        Text("@\(item.pullRequest.user.login)")
                        Text(displayedDateText)
                        if let milestone = item.pullRequest.milestone?.title {
                            Label(milestone, systemImage: "flag")
                        }
                        // Con la columna «Estado» visible, estos avisos sobrarían aquí.
                        if !(showStatusColumns && showsStateColumn) {
                            if item.hasConflicts {
                                Label("Conflictos", systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                    .help("Tiene conflictos con la rama base")
                            }
                            if let status = item.pullRequest.ciStatus {
                                Label(status.label, systemImage: status.symbol)
                                    .foregroundStyle(status.color)
                            } else if item.pullRequest.ciError != nil {
                                Label("CI no disponible", systemImage: "questionmark.circle")
                                    .foregroundStyle(.secondary)
                                    .help(item.pullRequest.ciError ?? "")
                            }
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if let reason = item.reason {
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Con la fila marcada, la zona del número también quita la marca.
            .overlay(alignment: .trailing) {
                if isVisited {
                    Button {
                        model.unmarkVisited(item.pullRequest.htmlUrl)
                    } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(width: 64)
                    .accessibilityHidden(true)
                }
            }

            if showStatusColumns {
                commentsColumn
                if showsStateColumn { stateColumn }
                if showsApprovers {
                    ApproversView(approvers: item.approvers, names: item.approverNames)
                }
            }

            if showsMergedBy { mergeColumn }

            if showsActionColumn {
                approveColumn
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, highlightsVisited ? 8 : 0)
        // Un click fuera de los botones de la fila quita la marca de visitada. Es un
        // botón y no `onTapGesture`, que dentro de `List` pierde casi todos los clicks.
        .background {
            if isVisited {
                Button {
                    model.unmarkVisited(item.pullRequest.htmlUrl)
                } label: {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.cyan.opacity(0.15))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Quitar la marca de visitada")
            }
        }
    }

    /// Hallazgos del equipo y comentarios míos, uno por línea.
    private var commentsColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            commentsLine("Hallazgos", summary: item.findings?.summaryText,
                         isAllResolved: item.findings?.isAllResolved == true)
                .help(findingsHelpText)
            HStack(spacing: 5) {
                commentsLine("Míos", summary: item.myComments?.commentsSummaryText,
                             isAllResolved: item.myComments?.isAllResolved == true)
                    .help(myCommentsHelpText)
                if item.hasMyComments {
                    Button {
                        NSWorkspace.shared.open(item.latestMyCommentUrl ?? item.pullRequest.htmlUrl)
                    } label: {
                        Image(systemName: "bubble.left.fill")
                            .font(.caption)
                            .foregroundStyle(.blue)
                            .padding(.horizontal, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Abrir tu último comentario en GitHub")
                }
            }
        }
        .frame(width: Self.commentsWidth, alignment: .leading)
    }

    private func commentsLine(_ title: String, summary: String?, isAllResolved: Bool) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .leading)
            Text(summary ?? "—")
                .monospacedDigit()
                .foregroundStyle(summary == nil ? .tertiary : isAllResolved ? .primary : .secondary)
            if isAllResolved {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        }
        .font(.caption)
        .lineLimit(1)
    }

    /// CI y conflictos: lo que GitHub dice de la PR, una línea por señal.
    private var stateColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let ci = item.pullRequest.ciStatus {
                stateLine(ci.label, symbol: ci.symbol, color: ci.color)
            } else {
                stateLine("CI sin confirmar", symbol: "questionmark.circle", color: .secondary)
                    .help(item.pullRequest.ciError ?? "GitHub no ha informado del CI de esta PR")
            }
            let conflicts = item.conflictStatus
            stateLine(
                conflicts == .unconfirmed ? "Conflictos sin confirmar" : conflicts.label,
                symbol: conflicts.symbol,
                color: conflicts.color
            )
            .help(conflicts.help)
        }
        .frame(width: Self.stateWidth, alignment: .leading)
    }

    private func stateLine(_ title: String, symbol: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .frame(width: 14)
            Text(title)
        }
        .font(.caption)
        .foregroundStyle(color)
        .lineLimit(1)
    }

    /// Mi approve si sigue vigente; si no, el botón «Aprobar» (con aviso si lo perdió).
    private var approveColumn: some View {
        VStack(spacing: 4) {
            if item.hasMyActiveApproval {
                // En naranja si la aprobé pero queda trabajo pendiente.
                stateLine(
                    "Tiene tu approve",
                    symbol: "checkmark.circle.fill",
                    color: item.approvalNeedsAttention ? .orange : .green
                )
                .help(item.approvalHelpText ?? "Aprobada por ti (pendiente de merge)")
            } else {
                if item.hasLostMyApproval {
                    stateLine("Approve perdido", symbol: "checkmark.circle.badge.xmark", color: .orange)
                        .help(item.approvalHelpText ?? "Perdió tu aprobación")
                }
                Button {
                    model.markVisited(item.pullRequest.htmlUrl)
                    NSWorkspace.shared.open(
                        PullRequestReviewURL.submitReviewURL(for: item.pullRequest.htmlUrl)
                    )
                } label: {
                    Label("Aprobar", systemImage: "checkmark.seal")
                        .font(.caption.weight(.medium))
                        .frame(width: 80)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Abrir «Submit review» de esta PR en GitHub")
            }
        }
        .frame(width: Self.actionWidth, alignment: .center)
    }

    /// En «Mergeadas»: quién la mergeó y si la aprobé.
    private var mergeColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let mergedBy = item.pullRequest.mergedBy?.login {
                stateLine("@\(mergedBy)", symbol: "arrow.triangle.merge", color: .primary)
                    .truncationMode(.tail)
                    .help(item.pullRequest.mergedAt.map {
                        "Mergeada por @\(mergedBy) el \($0.formatted(date: .abbreviated, time: .shortened))"
                    } ?? "Mergeada por @\(mergedBy)")
            } else {
                stateLine("—", symbol: "arrow.triangle.merge", color: .secondary)
                    .help("GitHub no indica quién la mergeó")
            }
            switch item.myApprovalStatus {
            case .approved:
                stateLine("Tiene tu approve", symbol: "checkmark.circle.fill", color: .purple)
                    .help("Aprobada por ti · Merged")
            case .lost:
                stateLine("Approve perdido", symbol: "checkmark.circle.badge.xmark", color: .orange)
                    .help("Perdió tu aprobación")
            case .none:
                stateLine("Sin tu approve", symbol: "circle.dashed", color: .secondary)
                    .help("No la aprobaste")
            }
        }
        .frame(width: Self.mergedByWidth, alignment: .leading)
    }
}

/// Un icono de «like» por cada approve vigente, con su autor en el tooltip.
/// Si no caben, el resto se resume en «+N», con sus logins en el tooltip.
private struct ApproversView: View {
    static let width: CGFloat = 110
    private static let maxIcons = 4
    let approvers: [String]
    let names: [String: String]
    @State private var shownApprover: String?

    var body: some View {
        let shown = approvers.prefix(Self.maxIcons)
        let rest = approvers.dropFirst(Self.maxIcons)
        HStack(spacing: 4) {
            if approvers.isEmpty {
                Text("—")
                    .foregroundStyle(.tertiary)
                    .help("Sin approves todavía")
            } else {
                Text("\(approvers.count)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .help(approvers.count == 1 ? "1 approve" : "\(approvers.count) approves")
                ForEach(Array(shown), id: \.self) { login in
                    Button { shownApprover = login } label: {
                        Image(systemName: "hand.thumbsup.fill")
                            .foregroundStyle(.green)
                    }
                    .buttonStyle(.plain)
                    .help("Aprobada por @\(login)")
                    .accessibilityLabel("Aprobada por @\(login)")
                    .popover(
                        isPresented: Binding(
                            get: { shownApprover == login },
                            set: { if !$0 { shownApprover = nil } }
                        )
                    ) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Aprobada por").font(.caption).foregroundStyle(.secondary)
                            Text("@\(login)").font(.headline).textSelection(.enabled)
                            if let name = names[login], !name.isEmpty {
                                Text(name).textSelection(.enabled)
                            }
                        }
                        .padding(12)
                    }
                }
                if !rest.isEmpty {
                    Text("+\(rest.count)")
                        .foregroundStyle(.secondary)
                        .help(rest.map { "@\($0)" }.joined(separator: ", "))
                }
            }
        }
        .font(.caption)
        .frame(width: Self.width, height: 24, alignment: .center)
    }
}

private struct SettingsView: View {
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
            ReviewRulesForm()
            Divider()
            ReviewRequestTemplateForm()
        }
        .padding(24)
        .frame(width: 520)
        .onDisappear { model.applyRules() }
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
                .frame(height: 130)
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
private struct ConnectionForm: View {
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
            SecureField(
                model.canUseStoredToken ? "Nuevo token (vacío: usar el guardado)" : "Token personal de GitHub",
                text: $token
            )
            .textFieldStyle(.roundedBorder)
            Text("Se aceptan tokens fine-grained y clásicos. Recomendado: fine-grained con Pull requests: Read y Commit statuses: Read. Un token clásico con scope repo también permite escritura y acceso a otros repositorios, aunque esta app solo realiza lecturas. La organización puede requerir aprobación o SSO.")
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

enum AppPhase: Equatable {
    case starting, setup, loading, ready

    /// Fase tras un fallo de carga: un 401 o no tener datos lleva a la pantalla
    /// de conexión; con datos ya cargados se mantiene la app con el aviso.
    static func afterFailure(_ error: Error, hasLoadedData: Bool) -> AppPhase {
        if (error as? GitHubError)?.isUnauthorized == true { return .setup }
        return hasLoadedData ? .ready : .setup
    }
}

/// Claves de la configuración guardada en UserDefaults. El token no está
/// aquí: se guarda solo en el Llavero.
enum SettingsKey {
    static let apiBaseURL = "apiBaseURL"
    static let owner = "repositoryOwner"
    static let repository = "repositoryName"
    static let ignoredAuthors = "ignoredAuthors"
    static let blockingLabels = "blockingLabels"
    static let blockingTitleTerms = "blockingTitleTerms"
    static let visitedPullRequests = "visitedPullRequests"
    static let reviewRequestTemplate = "reviewRequestTemplate"
}

/// URLs de la API de GitHub: GitHub.com o GitHub Enterprise Server.
enum GitHubAPI {
    static let defaultBaseURL = "https://api.github.com"

    /// URL base normalizada (sin barra final). Solo https, para no enviar el
    /// token sin cifrar.
    static func baseURL(from text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty,
              url.query == nil, url.fragment == nil else { return nil }
        return url
    }

    /// Ruta relativa (`/user`) o URL absoluta (enlace `next` de la paginación).
    /// Una URL absoluta solo se acepta en el mismo host: el token no sale de él.
    static func url(for path: String, base: URL) -> URL? {
        if path.hasPrefix("/") { return URL(string: base.absoluteString + path) }
        guard let url = URL(string: path), url.scheme?.lowercased() == "https",
              url.host?.lowercased() == base.host?.lowercased() else { return nil }
        return url
    }

    /// GitHub.com: `<base>/graphql`. Enterprise Server: `/api/v3` → `/api/graphql`.
    static func graphQLURL(base: URL) -> URL? {
        let text = base.absoluteString
        if text.hasSuffix("/api/v3") { return URL(string: String(text.dropLast(3)) + "/graphql") }
        return URL(string: text + "/graphql")
    }
}

/// Configuración de conexión leída de UserDefaults.
struct ConnectionSettings: Equatable {
    let baseURL: URL
    let owner: String
    let repository: String

    /// Identifica lo cargado: cambiar servidor o repositorio reinicia los datos.
    var key: String { "\(baseURL.absoluteString)|\(owner)/\(repository)" }

    static func load(from defaults: UserDefaults = .standard) throws -> ConnectionSettings {
        let text = defaults.string(forKey: SettingsKey.apiBaseURL) ?? GitHubAPI.defaultBaseURL
        guard let baseURL = GitHubAPI.baseURL(from: text) else { throw ConfigurationError.invalidAPIURL }
        let owner = (defaults.string(forKey: SettingsKey.owner) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let repository = (defaults.string(forKey: SettingsKey.repository) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !owner.isEmpty, !repository.isEmpty else { throw ConfigurationError.missingRepository }
        return ConnectionSettings(baseURL: baseURL, owner: owner, repository: repository)
    }
}

enum ConfigurationError: LocalizedError, Equatable {
    case invalidAPIURL, missingRepository

    var errorDescription: String? {
        switch self {
        case .invalidAPIURL: "La URL de la API no es válida: debe empezar por https://."
        case .missingRepository: "Indica el propietario y el repositorio en Ajustes."
        }
    }
}

/// Reglas configurables de «Para revisar». Valores en minúsculas.
struct ReviewRules: Equatable {
    static let defaultIgnoredAuthors = "dependabot[bot], renovate[bot]"
    static let defaultBlockingLabels = "blocked, do-not-review, wip, hold"
    static let defaultBlockingTitleTerms = "wip, do not merge"
    static let `default` = ReviewRules(
        ignoredAuthors: list(defaultIgnoredAuthors),
        blockingLabels: list(defaultBlockingLabels),
        blockingTitleTerms: list(defaultBlockingTitleTerms)
    )

    var ignoredAuthors: [String]
    var blockingLabels: [String]
    var blockingTitleTerms: [String]
    static func list(_ text: String) -> [String] {
        text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    static func load(from defaults: UserDefaults = .standard) -> ReviewRules {
        ReviewRules(
            ignoredAuthors: list(defaults.string(forKey: SettingsKey.ignoredAuthors) ?? defaultIgnoredAuthors),
            blockingLabels: list(defaults.string(forKey: SettingsKey.blockingLabels) ?? defaultBlockingLabels),
            blockingTitleTerms: list(defaults.string(forKey: SettingsKey.blockingTitleTerms) ?? defaultBlockingTitleTerms)
        )
    }
}

@MainActor
final class ReviewDeskModel: ObservableObject {
    @Published private(set) var phase: AppPhase = .starting
    @Published private(set) var pullRequests: [PullRequestItem] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isVerifying = false
    @Published private(set) var hasStoredToken = false
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var progress: (done: Int, total: Int)?
    @Published var errorMessage: String? {
        didSet { errorDetails = nil }
    }
    @Published private(set) var errorDetails: String?
    @Published private(set) var notice: String?
    @Published var candidateFilter = CandidateFilter()
    @Published var commentedFilter = CandidateFilter(draftFilter: .all, sortOrder: .createdNewestFirst)
    @Published var mineFilter = CandidateFilter(draftFilter: .all, sortOrder: .createdNewestFirst)
    @Published var approvedFilter = CandidateFilter.approvedDefault
    /// URL de las PR que ya he abierto desde la app, como los enlaces visitados.
    @Published private(set) var visitedPullRequests = Set(
        UserDefaults.standard.stringArray(forKey: SettingsKey.visitedPullRequests) ?? []
    )
    /// Rama base de «Mergeadas». Cambiarla vuelve a cargar la lista.
    @Published var mergedBase = MergedSearch.defaultBaseBranch {
        didSet { if mergedBase != oldValue { resetMerged() } }
    }
    /// Autor de las PR mergeadas; por defecto, el usuario conectado.
    @Published var mergedAuthor = MergedAuthor.currentUser {
        didSet { if mergedAuthor != oldValue { resetMerged() } }
    }
    /// Ramas protegidas del repositorio, para el desplegable de rama base.
    @Published private(set) var offeredBranches: [String] = []
    private var offeredBranchesRepository: String?
    /// PR mergeadas encontradas hasta ahora, por número. Puede incluir más de
    /// las que se muestran (ver `loadedMerged`).
    @Published private(set) var mergedPulls: [Int: PullRequestItem] = [:]
    /// Cuántas mergeadas se pueden mostrar: crece de `MergedSearch.pageSize`
    /// en `pageSize`. Es 0 hasta que se abre la pestaña por primera vez.
    @Published private(set) var mergedLimit = 0
    @Published private(set) var isLoadingMerged = false
    @Published private var mergedProgress = MergedSearch.Progress()
    @Published private(set) var mergedError: String? {
        didSet { mergedErrorDetails = nil }
    }
    @Published private(set) var mergedErrorDetails: String?
    private var login: String?
    /// Cambia al reiniciar las aprobadas, para descartar cargas en curso obsoletas.
    @Published private var mergedGeneration = 0
    private var loadedRepository: String?
    /// Token leído una sola vez del Llavero por ejecución, para no repetir
    /// diálogos de acceso. Nunca se registra ni se muestra.
    private var token: String?
    private var tokenRejected = false
    private var keychainReadFailed = false

    var isBusy: Bool { isLoading || isVerifying }
    var canUseStoredToken: Bool { (token != nil && !tokenRejected) || keychainReadFailed }
    /// Título del aviso de carga: la primera vez se cargan las PR; después,
    /// al pulsar «Actualizar», se buscan novedades sobre lo que ya se ve.
    var loadingTitle: String {
        pullRequests.isEmpty ? "Cargando las pull requests…" : "Obteniendo las últimas actualizaciones…"
    }
    var progressText: String {
        guard let progress, progress.total > 0 else { return "Conectando con GitHub…" }
        return "Cargando PR \(progress.done) de \(progress.total)…"
    }

    func start() async {
        guard phase == .starting else { return }
        // Las pruebas usan la app como host: no tocar el Llavero (evita diálogos).
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            phase = .setup
            return
        }
        readStoredToken()
        guard token != nil else {
            phase = .setup
            return
        }
        await refresh()
    }

    private func readStoredToken() {
        do {
            token = try KeychainTokenStore.read()
            hasStoredToken = token != nil
            keychainReadFailed = false
        } catch {
            token = nil
            keychainReadFailed = true
            errorMessage = error.localizedDescription
        }
    }

    /// Reintenta con el token guardado (relee el Llavero solo si antes falló).
    func retry() async -> Bool {
        if keychainReadFailed { readStoredToken() }
        guard token != nil, !tokenRejected else {
            phase = phase == .ready ? .ready : .setup
            return false
        }
        await refresh()
        return phase == .ready && errorMessage == nil
    }

    /// Comprueba el token con GitHub y, solo si GitHub lo acepta, lo guarda
    /// (sustituyendo el anterior) y carga las PR.
    func connect(token input: String) async -> Bool {
        notice = nil
        let candidate: String
        do {
            candidate = try validatedToken(input)
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
        let settings: ConnectionSettings
        do {
            settings = try ConnectionSettings.load()
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
        isVerifying = true
        errorMessage = nil
        do {
            _ = try await GitHubClient(token: candidate, baseURL: settings.baseURL).currentUser()
        } catch {
            isVerifying = false
            errorMessage = error.localizedDescription
            errorDetails = ErrorReport.details(for: error)
            return false
        }
        do {
            try KeychainTokenStore.save(candidate)
        } catch {
            isVerifying = false
            errorMessage = error.localizedDescription
            return false
        }
        isVerifying = false
        token = candidate
        hasStoredToken = true
        tokenRejected = false
        keychainReadFailed = false
        pullRequests = []
        resetMerged()
        loadedRepository = nil
        lastUpdated = nil
        await refresh()
        return phase == .ready && errorMessage == nil
    }

    func deleteToken() {
        do {
            try KeychainTokenStore.delete()
            token = nil
            hasStoredToken = false
            tokenRejected = false
            keychainReadFailed = false
            pullRequests = []
            resetMerged()
            loadedRepository = nil
            lastUpdated = nil
            errorMessage = nil
            notice = "Token eliminado de este Mac. No se ha revocado en GitHub."
            phase = .setup
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func items(for section: ReviewSection) -> [PullRequestItem] {
        switch section {
        case .commented:
            commentedFilter.applyToCommented(to: pullRequests)
        case .mine:
            mineFilter.applyToMine(to: pullRequests)
        case .candidates:
            candidateFilter.apply(to: pullRequests)
        case .approved:
            approvedMonths.flatMap(\.items)
        }
    }

    func filterAuthors(for section: ReviewSection) -> [String] {
        let base: [PullRequestItem]
        let selected: String?
        switch section {
        case .commented:
            base = pullRequests.filter(\.belongsInCommented)
            selected = commentedFilter.author
        case .mine:
            base = pullRequests.filter(\.belongsInMine)
            selected = mineFilter.author
        case .candidates:
            base = pullRequests.filter(\.isUnreviewedOpenPullRequest)
            selected = candidateFilter.author
        case .approved:
            base = loadedMerged
            selected = approvedFilter.author
        }
        // El desplegable no ofrece cuentas cuyo usuario contenga "bot".
        var logins = Set(base.map(\.pullRequest.user.login).filter {
            $0.range(of: "bot", options: .caseInsensitive) == nil
        })
        if let selected { logins.insert(selected) }
        return logins.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func filterMilestones(for section: ReviewSection) -> [String] {
        let base: [PullRequestItem]
        let selected: MilestoneFilter
        switch section {
        case .commented:
            base = pullRequests.filter(\.belongsInCommented)
            selected = commentedFilter.milestone
        case .mine:
            base = pullRequests.filter(\.belongsInMine)
            selected = mineFilter.milestone
        case .candidates:
            base = pullRequests.filter(\.isUnreviewedOpenPullRequest)
            selected = candidateFilter.milestone
        case .approved:
            base = loadedMerged
            selected = approvedFilter.milestone
        }
        var titles = Set(base.compactMap { $0.pullRequest.milestone?.title })
        if case .titled(let title) = selected { titles.insert(title) }
        return titles.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var currentLogin: String? { login }

    /// Ramas que ofrece el desplegable: solo `develop` y `release/*` (las del
    /// repositorio y las bases de las PR conocidas), más la elegida.
    var mergedBranchOptions: [String] {
        var names = Set(offeredBranches)
        names.formUnion(pullRequests.compactMap(\.pullRequest.baseRefName))
        names.formUnion(mergedPulls.values.compactMap(\.pullRequest.baseRefName))
        names = names.filter(MergedSearch.isOfferedBranch)
        names.insert(MergedSearch.defaultBaseBranch)
        names.insert(mergedBase)
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Autores que ofrece el desplegable, sin bots ni el usuario conectado
    /// (que tiene su propia opción): los de las PR abiertas y las mergeadas cargadas.
    var mergedAuthorOptions: [String] {
        var logins = Set((pullRequests + Array(mergedPulls.values)).map(\.pullRequest.user.login))
        if case .login(let selected) = mergedAuthor { logins.insert(selected) }
        let filtered = logins.filter { candidate in
            candidate.range(of: "bot", options: .caseInsensitive) == nil
                && candidate.caseInsensitiveCompare(login ?? "") != .orderedSame
        }
        return filtered.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// PR mergeadas que se muestran, sin filtrar.
    private var loadedMerged: [PullRequestItem] {
        mergedProgress.visible(mergedPulls.values, limit: mergedLimit)
    }

    /// «Mergeadas» agrupadas por mes de merge, del más reciente al más antiguo. El filtro
    /// y el orden se aplican dentro de cada mes.
    var approvedMonths: [(month: Date, items: [PullRequestItem])] {
        let byMonth = Dictionary(grouping: loadedMerged) { MergedSearch.startOfMonth($0.date) }
        return byMonth.keys.sorted(by: >).compactMap { month in
            let items = approvedFilter.applyToApproved(to: byMonth[month] ?? [])
            return items.isEmpty ? nil : (month, items)
        }
    }

    var hasMoreMerged: Bool {
        !mergedProgress.isExhausted || mergedPulls.count > mergedLimit
    }

    /// Cambia cuando la fila final de «Aprobadas» debe volver a pedir PR.
    var mergedTrigger: String { "\(mergedGeneration)-\(mergedLimit)-\(isLoading)" }

    /// Para el scroll infinito: carga sin atarse a la vida de la vista.
    func requestMoreMerged() {
        Task { await loadMoreMerged() }
    }

    func loadMoreMerged() async {
        guard let token, !tokenRejected, let login,
              hasMoreMerged, !isLoadingMerged, !isLoading,
              let settings = try? ConnectionSettings.load(),
              loadedRepository == settings.key else { return }
        let generation = mergedGeneration
        let target = mergedLimit + MergedSearch.pageSize
        let base = mergedBase
        let author = mergedAuthor.login(currentUser: login)
        isLoadingMerged = true
        mergedError = nil
        defer {
            if generation == mergedGeneration { isLoadingMerged = false }
        }
        let client = GitHubClient(token: token, baseURL: settings.baseURL)
        if offeredBranchesRepository != settings.key {
            offeredBranchesRepository = settings.key
            // Solo sirve para el desplegable: si falla, se ofrecen las demás ramas.
            offeredBranches = (try? await client.offeredBranches(
                owner: settings.owner, repository: settings.repository
            )) ?? []
            guard generation == mergedGeneration else { return }
        }
        do {
            while !mergedProgress.isExhausted,
                  mergedProgress.visible(mergedPulls.values, limit: target).count < target {
                let result = try await client.mergedPullRequests(
                    owner: settings.owner, repository: settings.repository, login: login,
                    base: base, author: author,
                    before: mergedProgress.searchBefore, skipping: mergedProgress.seen
                )
                guard generation == mergedGeneration else { return }
                merge(merged: result.items)
                mergedProgress.record(result.found, totalCount: result.totalCount)
            }
            mergedLimit = target
        } catch {
            guard generation == mergedGeneration else { return }
            if (error as? GitHubError)?.isUnauthorized == true { tokenRejected = true }
            mergedError = error.localizedDescription
            mergedErrorDetails = ErrorReport.details(for: error)
        }
    }

    private func merge(merged newItems: [PullRequestItem]) {
        for item in newItems {
            if let existing = mergedPulls[item.id], existing.date >= item.date { continue }
            mergedPulls[item.id] = item
        }
    }

    private func resetMerged() {
        mergedGeneration += 1
        mergedPulls = [:]
        mergedLimit = 0
        mergedProgress = MergedSearch.Progress()
        mergedError = nil
        isLoadingMerged = false
    }

    func refresh() async {
        guard let token, !tokenRejected else {
            phase = .setup
            return
        }
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        notice = nil
        progress = nil
        defer {
            isLoading = false
            progress = nil
        }
        let settings: ConnectionSettings
        do {
            settings = try ConnectionSettings.load()
        } catch {
            errorMessage = error.localizedDescription
            phase = .setup
            return
        }
        let configuredRepository = settings.key
        if let loadedRepository, loadedRepository != configuredRepository {
            pullRequests = []
            lastUpdated = nil
            candidateFilter = CandidateFilter()
            commentedFilter = CandidateFilter(draftFilter: .all, sortOrder: .createdNewestFirst)
            mineFilter = CandidateFilter(draftFilter: .all, sortOrder: .createdNewestFirst)
            approvedFilter = .approvedDefault
            mergedBase = MergedSearch.defaultBaseBranch
            mergedAuthor = .currentUser
            offeredBranches = []
            offeredBranchesRepository = nil
            resetMerged()
        }
        if pullRequests.isEmpty { phase = .loading }
        do {
            let client = GitHubClient(token: token, baseURL: settings.baseURL)
            let result = try await client.load(
                owner: settings.owner,
                repository: settings.repository,
                onPage: { [weak self] loaded, total in
                    self?.show(partial: loaded, total: total, repository: configuredRepository)
                }
            )
            // «Mergeadas» no se pide aquí: se carga al abrir su pestaña.
            resetMerged()
            login = result.login
            let rules = ReviewRules.load()
            pullRequests = result.items.map { $0.with(rules: rules) }
            reconcileCandidateFilter()
            loadedRepository = configuredRepository
            lastUpdated = .now
            phase = .ready
        } catch {
            if (error as? GitHubError)?.isUnauthorized == true { tokenRejected = true }
            errorMessage = error.localizedDescription
            errorDetails = ErrorReport.details(for: error)
            phase = AppPhase.afterFailure(error, hasLoadedData: !pullRequests.isEmpty)
        }
    }

    /// Pinta los lotes recibidos sin esperar al resto. Al actualizar, las PR que
    /// ya estaban se conservan hasta que la carga termina.
    private func show(partial items: [PullRequestItem], total: Int, repository: String) {
        progress = (items.count, total)
        guard !items.isEmpty else { return }
        let rules = ReviewRules.load()
        let received = Set(items.map(\.id))
        pullRequests = (pullRequests.filter { !received.contains($0.id) } + items.map { $0.with(rules: rules) })
            .sorted { $0.pullRequest.createdAt < $1.pullRequest.createdAt }
        loadedRepository = repository
        phase = .ready
    }

    private func reconcileCandidateFilter() {
        reconcile(&candidateFilter, against: pullRequests.filter(\.isUnreviewedOpenPullRequest))
        reconcile(&commentedFilter, against: pullRequests.filter(\.belongsInCommented))
        reconcile(&mineFilter, against: pullRequests.filter(\.belongsInMine))
    }

    private func reconcile(_ filter: inout CandidateFilter, against items: [PullRequestItem]) {
        if let selectedAuthor = filter.author {
            let exists = items.contains {
                $0.pullRequest.user.login.caseInsensitiveCompare(selectedAuthor) == .orderedSame
            }
            if !exists { filter.author = nil }
        }
        if case .titled(let selectedMilestone) = filter.milestone {
            let exists = items.contains {
                $0.pullRequest.milestone?.title.localizedCaseInsensitiveCompare(selectedMilestone) == .orderedSame
            }
            if !exists { filter.milestone = .all }
        }
    }

    /// Aplica las reglas de Ajustes a las PR ya cargadas, sin volver a pedirlas.
    func markVisited(_ url: URL) {
        guard visitedPullRequests.insert(url.absoluteString).inserted else { return }
        UserDefaults.standard.set(Array(visitedPullRequests), forKey: SettingsKey.visitedPullRequests)
    }

    func unmarkVisited(_ url: URL) {
        guard visitedPullRequests.remove(url.absoluteString) != nil else { return }
        UserDefaults.standard.set(Array(visitedPullRequests), forKey: SettingsKey.visitedPullRequests)
    }

    func applyRules() {
        let rules = ReviewRules.load()
        guard pullRequests.contains(where: { $0.rules != rules }) else { return }
        pullRequests = pullRequests.map { $0.with(rules: rules) }
        reconcileCandidateFilter()
    }
}

private enum KeychainTokenStore {
    private static let service = "com.reviewdesk.github-token"
    private static let account = "personal-access-token"

    static func read() throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let token = String(data: data, encoding: .utf8) else {
            throw KeychainError(status)
        }
        return token
    }

    static func save(_ token: String) throws {
        let trimmedToken = try validatedToken(token)
        let data = Data(trimmedToken.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query
            insert[kSecValueData as String] = data
            let addStatus = SecItemAdd(insert as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError(addStatus) }
        } else if status != errSecSuccess {
            throw KeychainError(status)
        }
    }

    static func delete() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status)
        }
    }
}

private struct KeychainError: LocalizedError {
    let status: OSStatus
    init(_ status: OSStatus) { self.status = status }
    var errorDescription: String? {
        switch status {
        case errSecAuthFailed, errSecInteractionNotAllowed:
            "El Llavero no permitió acceder al token."
        default:
            "No se pudo guardar o leer el token del Llavero (código \(status))."
        }
    }
}

func validatedToken(_ token: String) throws -> String {
    let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedToken.isEmpty else { throw TokenValidationError() }
    return trimmedToken
}

private struct TokenValidationError: LocalizedError {
    var errorDescription: String? {
        "Introduce un token de GitHub."
    }
}

enum MyApprovalStatus: Equatable {
    case none
    /// Aprobada por mí en el commit actual (aún no mergeada).
    case approved
    /// Aprobé esta PR, pero perdió mi aprobación (review descartada o nuevos commits).
    case lost
}

enum ConflictStatus: Equatable {
    case conflicts, clean, unconfirmed

    init(mergeableState: String?) {
        switch mergeableState {
        case "dirty": self = .conflicts
        case "clean", "behind", "unstable": self = .clean
        default: self = .unconfirmed
        }
    }

    var label: String {
        switch self {
        case .conflicts: "Conflictos"
        case .clean: "Sin conflictos"
        case .unconfirmed: "Sin confirmar"
        }
    }

    var symbol: String {
        switch self {
        case .conflicts: "exclamationmark.triangle.fill"
        case .clean: "checkmark.circle"
        case .unconfirmed: "questionmark.circle"
        }
    }

    var color: Color {
        switch self {
        case .conflicts: .orange
        case .clean: .green
        case .unconfirmed: .secondary
        }
    }

    var help: String {
        switch self {
        case .conflicts: "Tiene conflictos con la rama base"
        case .clean: "Sin conflictos con la rama base"
        case .unconfirmed: "GitHub no ha confirmado si tiene conflictos"
        }
    }
}

enum DraftFilter: String, CaseIterable, Identifiable {
    case readyOnly
    case draftOnly
    case all

    var id: String { rawValue }
    var title: String {
        switch self {
        case .readyOnly: "Abiertos"
        case .draftOnly: "Draft"
        case .all: "Todos"
        }
    }
}

enum MilestoneFilter: Hashable {
    case all
    case none
    case titled(String)
}

enum CandidateSortOrder: String, CaseIterable, Identifiable {
    case createdOldestFirst
    case createdNewestFirst
    case updatedNewestFirst
    case updatedOldestFirst
    case approvedNewestFirst
    case approvedOldestFirst

    /// Solo «Mergeadas» ordena por fecha de merge (`approved…`).
    static let openOptions: [CandidateSortOrder] = [
        .createdOldestFirst, .createdNewestFirst, .updatedNewestFirst, .updatedOldestFirst
    ]
    static let approvedOptions: [CandidateSortOrder] = [.approvedNewestFirst, .approvedOldestFirst] + openOptions

    var id: String { rawValue }
    var title: String {
        switch self {
        case .createdOldestFirst: "Creación: más antiguas"
        case .createdNewestFirst: "Creación: más recientes"
        case .updatedNewestFirst: "Actualización: más recientes"
        case .updatedOldestFirst: "Actualización: más antiguas"
        case .approvedNewestFirst: "Merge: más recientes"
        case .approvedOldestFirst: "Merge: más antiguas"
        }
    }

    var isAscending: Bool {
        switch self {
        case .createdOldestFirst, .updatedOldestFirst, .approvedOldestFirst: true
        case .createdNewestFirst, .updatedNewestFirst, .approvedNewestFirst: false
        }
    }

    var usesUpdatedDate: Bool {
        switch self {
        case .updatedNewestFirst, .updatedOldestFirst: true
        case .createdOldestFirst, .createdNewestFirst, .approvedNewestFirst, .approvedOldestFirst: false
        }
    }

    var usesApprovalDate: Bool {
        self == .approvedNewestFirst || self == .approvedOldestFirst
    }

    func date(for item: PullRequestItem) -> Date {
        switch self {
        case .createdOldestFirst, .createdNewestFirst:
            item.pullRequest.createdAt
        case .updatedNewestFirst, .updatedOldestFirst:
            item.pullRequest.updatedAt ?? item.pullRequest.createdAt
        case .approvedNewestFirst, .approvedOldestFirst:
            item.date
        }
    }
}

struct CandidateFilter: Equatable {
    static let approvedDefault = CandidateFilter(draftFilter: .all, sortOrder: .approvedNewestFirst)

    var author: String?
    var milestone: MilestoneFilter = .all
    var draftFilter: DraftFilter = .readyOnly
    var sortOrder: CandidateSortOrder = .createdOldestFirst
    var prioritizeLostApproval = false
    /// Texto que debe contener el título, en cualquier parte (como LIKE %texto%); vacío = todas.
    var titlePrefix = ""

    func matchesTitle(_ pullRequest: PullRequest) -> Bool {
        let prefix = titlePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty else { return true }
        return pullRequest.title.range(of: prefix, options: .caseInsensitive) != nil
    }

    func hasActiveFilters(
        defaultDraft: DraftFilter = .readyOnly,
        defaultSort: CandidateSortOrder = .createdOldestFirst
    ) -> Bool {
        author != nil
            || milestone != .all
            || !titlePrefix.isEmpty
            || draftFilter != defaultDraft
            || sortOrder != defaultSort
            || prioritizeLostApproval
    }

    func matchesDraft(_ pullRequest: PullRequest) -> Bool {
        switch draftFilter {
        case .readyOnly: !pullRequest.draft
        case .draftOnly: pullRequest.draft
        case .all: true
        }
    }

    func matchesAuthor(_ pullRequest: PullRequest) -> Bool {
        guard let author else { return true }
        return pullRequest.user.login.caseInsensitiveCompare(author) == .orderedSame
    }

    func matchesMilestone(_ pullRequest: PullRequest) -> Bool {
        switch milestone {
        case .all:
            true
        case .none:
            pullRequest.milestone == nil
        case .titled(let title):
            pullRequest.milestone?.title.localizedCaseInsensitiveCompare(title) == .orderedSame
        }
    }

    /// Hay un filtro que puede dejar fuera PR de «Aprobadas» (el orden no cuenta).
    var narrowsApproved: Bool { author != nil || milestone != .all || !titlePrefix.isEmpty }

    func applyToApproved(to items: [PullRequestItem]) -> [PullRequestItem] {
        let filtered = items.filter { item in
            matchesAuthor(item.pullRequest) && matchesMilestone(item.pullRequest)
                && matchesTitle(item.pullRequest)
        }
        return sort(filtered, prioritizeLostApproval: false)
    }

    func lostApprovalCount(in items: [PullRequestItem]) -> Int {
        items.filter { item in
            item.belongsInCommented
                && item.hasLostMyApproval
                && matchesDraft(item.pullRequest)
                && matchesAuthor(item.pullRequest)
                && matchesMilestone(item.pullRequest)
                && matchesTitle(item.pullRequest)
        }.count
    }

    func apply(to items: [PullRequestItem]) -> [PullRequestItem] {
        let filtered = items.filter { item in
            item.isCandidate(draftFilter: draftFilter)
                && matchesAuthor(item.pullRequest)
                && matchesMilestone(item.pullRequest)
                && matchesTitle(item.pullRequest)
        }
        return sort(filtered, prioritizeLostApproval: false)
    }

    func applyToCommented(to items: [PullRequestItem]) -> [PullRequestItem] {
        let filtered = items.filter { item in
            item.belongsInCommented
                && matchesDraft(item.pullRequest)
                && matchesAuthor(item.pullRequest)
                && matchesMilestone(item.pullRequest)
                && matchesTitle(item.pullRequest)
        }
        return sort(filtered, prioritizeLostApproval: prioritizeLostApproval)
    }

    func applyToMine(to items: [PullRequestItem]) -> [PullRequestItem] {
        let filtered = items.filter { item in
            item.belongsInMine
                && matchesDraft(item.pullRequest)
                && matchesAuthor(item.pullRequest)
                && matchesMilestone(item.pullRequest)
                && matchesTitle(item.pullRequest)
        }
        return sort(filtered, prioritizeLostApproval: false)
    }

    private func sort(_ items: [PullRequestItem], prioritizeLostApproval: Bool) -> [PullRequestItem] {
        items.sorted { lhs, rhs in
            if prioritizeLostApproval && lhs.hasLostMyApproval != rhs.hasLostMyApproval {
                return lhs.hasLostMyApproval
            }
            let lhsDate = sortOrder.date(for: lhs)
            let rhsDate = sortOrder.date(for: rhs)
            if lhsDate != rhsDate {
                return sortOrder.isAscending ? lhsDate < rhsDate : lhsDate > rhsDate
            }
            if lhs.recommendationScore != rhs.recommendationScore {
                return lhs.recommendationScore > rhs.recommendationScore
            }
            return lhs.pullRequest.number < rhs.pullRequest.number
        }
    }
}

struct ReviewThreadInfo: Equatable {
    let rootAuthorLogin: String?
    let rootAuthorIsBot: Bool
    let isResolved: Bool
    let commentCount: Int
}

struct PullRequestFindings: Equatable {
    let total: Int
    let resolved: Int

    var isAllResolved: Bool {
        total > 0 && resolved >= total
    }

    var summaryText: String {
        let minorLabel = total == 1 ? "minor" : "minors"
        let resolvedLabel = resolved == 1 ? "corregido" : "corregidos"
        return "\(total) \(minorLabel) / \(resolved) \(resolvedLabel)"
    }

    /// Resumen de «mis comentarios»: «2 comentarios / 2 aplicados».
    var commentsSummaryText: String {
        let commentLabel = total == 1 ? "comentario" : "comentarios"
        let appliedLabel = resolved == 1 ? "aplicado" : "aplicados"
        return "\(total) \(commentLabel) / \(resolved) \(appliedLabel)"
    }

    /// Mis hilos de review: aplicado = resuelto o respondido, igual que los hallazgos.
    static func summarizeMine(threads: [ReviewThreadInfo], login: String) -> PullRequestFindings? {
        let mine = threads.filter {
            $0.rootAuthorLogin?.caseInsensitiveCompare(login) == .orderedSame
        }
        guard !mine.isEmpty else { return nil }
        return PullRequestFindings(
            total: mine.count,
            resolved: mine.filter { $0.isResolved || $0.commentCount > 1 }.count
        )
    }

    static func summarize(
        threads: [ReviewThreadInfo],
        pullRequestAuthor: String
    ) -> PullRequestFindings? {
        let teammateThreads = threads.filter { thread in
            if thread.rootAuthorIsBot { return false }
            if let login = thread.rootAuthorLogin {
                if login.lowercased().hasSuffix("[bot]") { return false }
                if login.caseInsensitiveCompare(pullRequestAuthor) == .orderedSame { return false }
            }
            return true
        }
        guard !teammateThreads.isEmpty else { return nil }
        let resolvedCount = teammateThreads.filter { $0.isResolved || $0.commentCount > 1 }.count
        return PullRequestFindings(total: teammateThreads.count, resolved: resolvedCount)
    }

    static func summarize(
        inlineComments: [GitHubComment],
        pullRequestAuthor: String
    ) -> PullRequestFindings? {
        summarize(threads: threads(from: inlineComments), pullRequestAuthor: pullRequestAuthor)
    }

    /// Hilos aproximados desde los comentarios en línea (sin saber si están resueltos).
    static func threads(from inlineComments: [GitHubComment]) -> [ReviewThreadInfo] {
        let repliesByRootId = Dictionary(grouping: inlineComments.compactMap { comment -> Int? in
            comment.inReplyToId
        }) { $0 }
        let roots = inlineComments.filter { $0.inReplyToId == nil }
        return roots.map { root in
            let replyCount = root.id.flatMap { repliesByRootId[$0]?.count } ?? 0
            return ReviewThreadInfo(
                rootAuthorLogin: root.user?.login,
                rootAuthorIsBot: root.user?.type == "Bot",
                isResolved: false,
                commentCount: 1 + replyCount
            )
        }
    }
}

struct PullRequestItem: Identifiable {
    let pullRequest: PullRequest
    let repository: String
    let currentUserLogin: String
    let hasMyActivity: Bool
    let hasMyComments: Bool
    let latestMyCommentUrl: URL?
    let myApprovalStatus: MyApprovalStatus
    let findings: PullRequestFindings?
    /// Mis hilos de review (comentarios en línea míos) y cuántos están aplicados.
    var myComments: PullRequestFindings? = nil
    /// Logins con un approve vigente; solo se calcula para las PR abiertas.
    var approvers: [String] = []
    /// Nombre de perfil de cada approver (por login), si GitHub lo dio.
    var approverNames: [String: String] = [:]
    let approvalDate: Date?
    let humanReviewCount: Int
    let hasCurrentHeadReviewByMe: Bool
    let changesRequestedOnCurrentHead: Bool
    let hasFixesAfterReview: Bool
    let hasOtherCurrentHeadApproval: Bool
    let isReviewRequested: Bool
    var rules: ReviewRules = .default

    var id: Int { pullRequest.number }

    func with(rules: ReviewRules) -> PullRequestItem {
        var copy = self
        copy.rules = rules
        return copy
    }
    /// En «Mergeadas», la fecha de merge; en las abiertas, la de mi aprobación.
    var date: Date { pullRequest.mergedAt ?? approvalDate ?? pullRequest.createdAt }
    var hasLostMyApproval: Bool { myApprovalStatus == .lost }
    /// Mi approve sigue vigente: no hace falta ofrecer «Aprobar». No depende de
    /// hallazgos, comentarios ni conflictos.
    var hasMyActiveApproval: Bool { myApprovalStatus == .approved }
    /// Lo que le falta a la PR para estar en orden: conflictos, minors sin corregir
    /// o comentarios míos sin aplicar. Vacío si no hay nada pendiente.
    var pendingWork: [String] {
        var pending: [String] = []
        if hasConflicts { pending.append("tiene conflictos con la rama base") }
        if let findings, !findings.isAllResolved {
            pending.append("\(findings.total - findings.resolved) de \(findings.total) minors sin corregir")
        }
        if let myComments, !myComments.isAllResolved {
            pending.append("\(myComments.total - myComments.resolved) de \(myComments.total) comentarios tuyos sin aplicar")
        }
        return pending
    }
    /// La aprobé y hay trabajo pendiente, o perdió mi aprobación: el icono de
    /// «Approve» se muestra en naranja.
    var approvalNeedsAttention: Bool {
        switch myApprovalStatus {
        case .approved: !pendingWork.isEmpty
        case .lost: true
        case .none: false
        }
    }
    /// Tooltip del icono de «Approve».
    var approvalHelpText: String? {
        let pending = pendingWork
        let detail = pending.isEmpty ? "" : "\n" + pending.map { "• \($0)" }.joined(separator: "\n")
        switch myApprovalStatus {
        case .approved where pending.isEmpty: return nil
        case .approved: return "Esta PR tiene trabajo por hacer" + detail
        case .lost:
            return pending.isEmpty
                ? "Perdió tu aprobación"
                : "Perdió tu aprobación y tiene trabajo por hacer" + detail
        case .none: return nil
        }
    }
    /// GitHub marca la PR como «dirty» cuando tiene conflictos con la rama base.
    var hasConflicts: Bool { pullRequest.mergeableState == "dirty" }
    var conflictStatus: ConflictStatus { ConflictStatus(mergeableState: pullRequest.mergeableState) }
    var belongsInCommented: Bool {
        pullRequest.state == "open" && !isMine
            && (hasMyActivity || hasMyComments || myApprovalStatus != .none)
    }
    var isMine: Bool {
        pullRequest.user.login.caseInsensitiveCompare(currentUserLogin) == .orderedSame
    }
    var belongsInMine: Bool { pullRequest.state == "open" && isMine }
    /// Los hilos se cargan para «Comentadas» y para «Mis PR»; en las mías hacen
    /// falta aunque todavía no haya respondido a nadie.
    static func needsFindings(
        for pullRequest: PullRequest,
        login: String,
        hasMyActivity: Bool,
        hasMyComments: Bool,
        myApprovalStatus: MyApprovalStatus
    ) -> Bool {
        guard pullRequest.state == "open" else { return false }
        let isMine = pullRequest.user.login.caseInsensitiveCompare(login) == .orderedSame
        return isMine || hasMyActivity || hasMyComments || myApprovalStatus != .none
    }
    var isOtherAuthorsOpenPullRequest: Bool {
        pullRequest.state == "open"
            && !isMine
            && !rules.ignoredAuthors.contains(pullRequest.user.login.lowercased())
    }
    var isUnreviewedOpenPullRequest: Bool {
        isOtherAuthorsOpenPullRequest && !hasMyActivity && !hasMyComments && myApprovalStatus == .none
    }
    var reason: String? {
        guard isCandidate else { return nil }
        let size = (pullRequest.additions ?? 0) + (pullRequest.deletions ?? 0)
        let sizeLabel = size <= 50 ? "pequeña" : size <= 300 ? "mediana" : "grande"
        let ci = pullRequest.ciStatus == .success ? "CI verde" : "CI sin confirmar"
        let conflicts = ["clean", "behind", "unstable"].contains(pullRequest.mergeableState ?? "")
            ? "sin conflictos"
            : "conflictos sin confirmar"
        let reviews = humanReviewCount == 0 ? "sin reviews humanas" : "\(humanReviewCount) reviewer(s) humano(s)"
        let followUp = hasFixesAfterReview ? "re-review: commits posteriores a reviews" : nil
        let requested = isReviewRequested ? "te han pedido review" : nil
        return ([sizeLabel, ci, conflicts, reviews, followUp, requested].compactMap { $0 }).joined(separator: " · ")
    }

    var recommendationScore: Int {
        let size = (pullRequest.additions ?? 0) + (pullRequest.deletions ?? 0)
        let sizeScore = size <= 50 ? 4 : size <= 200 ? 3 : size <= 500 ? 1 : -3
        let fileScore = (pullRequest.changedFiles ?? Int.max) <= 5 ? 1 : 0
        let ageDays = max(0, Calendar.current.dateComponents([.day], from: pullRequest.createdAt, to: .now).day ?? 0)
        let ageScore = min(2, ageDays / 3)
        let ciScore = pullRequest.ciStatus == .success ? 2 : pullRequest.ciStatus == .pending ? -1 : 0
        let reviewerScore = humanReviewCount == 0 ? 2 : 0
        let reReviewScore = hasFixesAfterReview ? 1 : 0
        let approvalScore = hasOtherCurrentHeadApproval ? -1 : 0
        let multipleReviewersScore = humanReviewCount >= 2 ? -2 : 0
        let behindScore = pullRequest.mergeableState == "behind" ? -1 : 0
        let requestedScore = isReviewRequested ? 3 : 0
        return sizeScore + fileScore + ageScore + ciScore + reviewerScore + reReviewScore
            + approvalScore + multipleReviewersScore + behindScore + requestedScore
    }

    func isCandidate(draftFilter: DraftFilter) -> Bool {
        let matchesDraft: Bool
        switch draftFilter {
        case .readyOnly: matchesDraft = !pullRequest.draft
        case .draftOnly: matchesDraft = pullRequest.draft
        case .all: matchesDraft = true
        }
        guard isUnreviewedOpenPullRequest,
              matchesDraft,
              !hasConflicts,
              pullRequest.ciStatus != .failure,
              pullRequest.ciStatus != .error,
              !hasCurrentHeadReviewByMe,
              !changesRequestedOnCurrentHead,
              approvalDate == nil,
              !Self.isBlocked(pullRequest, rules: rules) else { return false }
        return true
    }

    var isCandidate: Bool {
        isCandidate(draftFilter: .readyOnly)
    }

    static func isBlocked(_ pullRequest: PullRequest, rules: ReviewRules = .default) -> Bool {
        pullRequest.labels.contains { rules.blockingLabels.contains($0.name.lowercased()) }
            || rules.blockingTitleTerms.contains { pullRequest.title.localizedCaseInsensitiveContains($0) }
    }

    static func hasComments(
        by login: String,
        reviews: [GitHubReview],
        issueComments: [GitHubComment],
        inlineComments: [GitHubComment]
    ) -> Bool {
        if issueComments.contains(where: { $0.user?.login.caseInsensitiveCompare(login) == .orderedSame }) {
            return true
        }
        if inlineComments.contains(where: { $0.user?.login.caseInsensitiveCompare(login) == .orderedSame }) {
            return true
        }
        return reviews.contains { review in
            guard review.user?.login.caseInsensitiveCompare(login) == .orderedSame else { return false }
            return isCommentReview(review)
        }
    }

    private static func isCommentReview(_ review: GitHubReview) -> Bool {
        if review.state == "COMMENTED" || review.state == "CHANGES_REQUESTED" {
            return true
        }
        if let body = review.body?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty {
            return true
        }
        return false
    }

    static func latestCommentURL(
        by login: String,
        reviews: [GitHubReview],
        issueComments: [GitHubComment],
        inlineComments: [GitHubComment]
    ) -> URL? {
        var candidates: [(date: Date, order: Int, url: URL)] = []
        var order = 0

        for comment in issueComments {
            guard comment.user?.login.caseInsensitiveCompare(login) == .orderedSame,
                  let url = comment.htmlUrl else { continue }
            candidates.append((comment.createdAt ?? .distantPast, order, url))
            order += 1
        }
        for comment in inlineComments {
            guard comment.user?.login.caseInsensitiveCompare(login) == .orderedSame,
                  let url = comment.htmlUrl else { continue }
            candidates.append((comment.createdAt ?? .distantPast, order, url))
            order += 1
        }
        for review in reviews {
            guard review.user?.login.caseInsensitiveCompare(login) == .orderedSame,
                  isCommentReview(review),
                  let url = review.htmlUrl else { continue }
            candidates.append((review.submittedAt ?? .distantPast, order, url))
            order += 1
        }

        return candidates.max { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            return lhs.order < rhs.order
        }?.url
    }

    /// La última review con decisión (aprobar, pedir cambios o descartada) de `login`.
    /// Un COMMENTED posterior no cambia la decisión.
    private static func latestDecision(in reviews: [GitHubReview], by login: String) -> GitHubReview? {
        let decisionStates = Set(["APPROVED", "DISMISSED", "CHANGES_REQUESTED"])
        let decisions = reviews.enumerated().filter { _, review in
            review.user?.login.caseInsensitiveCompare(login) == .orderedSame
                && decisionStates.contains(review.state)
        }
        return decisions.max(by: { lhs, rhs in
            let leftDate = lhs.element.submittedAt ?? .distantPast
            let rightDate = rhs.element.submittedAt ?? .distantPast
            if leftDate != rightDate { return leftDate < rightDate }
            return lhs.offset < rhs.offset
        })?.element
    }

    /// Quién tiene la PR aprobada ahora (su última decisión es APPROVED), sin el
    /// autor, ordenados por login. Igual que `myApprovalStatus`, un approve que
    /// GitHub mantiene en APPROVED tras nuevos commits sigue contando.
    static func currentApprovers(in reviews: [GitHubReview], excluding author: String) -> [String] {
        var seen = Set<String>()
        let logins = reviews.compactMap(\.user?.login).filter {
            $0.caseInsensitiveCompare(author) != .orderedSame && seen.insert($0.lowercased()).inserted
        }
        return logins
            .filter { latestDecision(in: reviews, by: $0)?.state == "APPROVED" }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    static func myApprovalStatus(
        in reviews: [GitHubReview],
        by login: String,
        currentHead: String?
    ) -> MyApprovalStatus {
        guard let latest = latestDecision(in: reviews, by: login) else {
            return .none
        }

        switch latest.state {
        case "APPROVED":
            // GitHub pasa la review a DISMISSED cuando nuevos cambios invalidan el approve;
            // si sigue en APPROVED (p. ej. tras un Update branch), el check sigue vigente.
            return .approved
        case "DISMISSED":
            return .lost
        default:
            return .none
        }
    }

    static func latestRecentApproval(
        in reviews: [GitHubReview],
        by login: String,
        since cutoff: Date
    ) -> Date? {
        reviews
            .filter { $0.user?.login.caseInsensitiveCompare(login) == .orderedSame && $0.state == "APPROVED" }
            .compactMap(\.submittedAt)
            .filter { $0 >= cutoff }
            .max()
    }
}

enum CIStatus: String, Decodable {
    case success, failure, pending, error
    var label: String {
        switch self {
        case .success: "CI verde"
        case .failure, .error: "CI fallido"
        case .pending: "CI pendiente"
        }
    }
    var symbol: String {
        switch self {
        case .success: "checkmark.circle.fill"
        case .failure, .error: "xmark.circle.fill"
        case .pending: "clock"
        }
    }
    var color: Color {
        switch self {
        case .success: .green
        case .failure, .error: .red
        case .pending: .orange
        }
    }
}

struct PullRequest: Decodable {
    let number: Int
    let title: String
    let state: String
    let createdAt: Date
    let updatedAt: Date?
    let user: GitHubUser
    let htmlUrl: URL
    let draft: Bool
    let additions: Int?
    let deletions: Int?
    let changedFiles: Int?
    let mergeableState: String?
    let head: PullHead?
    let labels: [GitHubLabel]
    let milestone: GitHubMilestone?
    let requestedReviewers: [GitHubUser]?
    var ciStatus: CIStatus?
    var ciError: String?
    /// Solo en «Mergeadas»: cuándo se mergeó, quién lo hizo y en qué rama.
    var mergedAt: Date? = nil
    var mergedBy: GitHubUser? = nil
    var baseRefName: String? = nil
}

struct PullHead: Decodable { let sha: String }
struct GitHubUser: Decodable {
    let login: String
    let type: String?
    /// Nombre visible del perfil; solo lo trae GraphQL y puede faltar.
    var name: String? = nil
}
struct GitHubLabel: Decodable { let name: String }
struct GitHubMilestone: Decodable, Hashable { let title: String }
struct GitHubReview: Decodable {
    let user: GitHubUser?
    let state: String
    let submittedAt: Date?
    let commitId: String?
    let body: String?
    let htmlUrl: URL?

    init(
        user: GitHubUser?,
        state: String,
        submittedAt: Date?,
        commitId: String?,
        body: String? = nil,
        htmlUrl: URL? = nil
    ) {
        self.user = user
        self.state = state
        self.submittedAt = submittedAt
        self.commitId = commitId
        self.body = body
        self.htmlUrl = htmlUrl
    }
}
struct GitHubComment: Decodable {
    let id: Int?
    let inReplyToId: Int?
    let user: GitHubUser?
    let htmlUrl: URL?
    let createdAt: Date?

    init(
        id: Int? = nil,
        inReplyToId: Int? = nil,
        user: GitHubUser?,
        htmlUrl: URL? = nil,
        createdAt: Date? = nil
    ) {
        self.id = id
        self.inReplyToId = inReplyToId
        self.user = user
        self.htmlUrl = htmlUrl
        self.createdAt = createdAt
    }
}
/// Autor elegido en «Mergeadas».
enum MergedAuthor: Hashable {
    case currentUser
    case all
    case login(String)

    /// Login que se busca, o nil para todos los autores.
    func login(currentUser: String) -> String? {
        switch self {
        case .currentUser: currentUser
        case .all: nil
        case .login(let login): login
        }
    }
}

struct GitHubBranch: Decodable { let name: String }

/// Búsqueda de PR mergeadas en una rama, de la actualizada más recientemente a
/// la más antigua, en páginas de `pageSize`.
enum MergedSearch {
    static let pageSize = 10
    /// Rama base que se muestra al abrir la pestaña.
    static let defaultBaseBranch = "develop"

    /// Solo `develop` y `release/*` se ofrecen en el selector de ramas.
    static func isOfferedBranch(_ name: String) -> Bool {
        name == defaultBaseBranch || (name.hasPrefix("release/") && name.count > "release/".count)
    }

    /// Hasta dónde ha llegado la búsqueda. Pagina por fecha de actualización y
    /// no por número de página, así no la corta el tope de 1000 resultados.
    struct Progress {
        private(set) var seen: Set<Int> = []
        private(set) var oldestUpdate: Date?
        private(set) var isExhausted = false

        /// La página siguiente incluye el segundo de la última PR vista, por si
        /// hay otras actualizadas en ese mismo segundo.
        var searchBefore: Date? { oldestUpdate?.addingTimeInterval(1) }

        mutating func record(_ found: [(number: Int, updatedAt: Date)], totalCount: Int) {
            let previousCount = seen.count
            seen.formUnion(found.map(\.number))
            if let oldest = found.map(\.updatedAt).min() { oldestUpdate = oldest }
            isExhausted = totalCount <= found.count || seen.count == previousCount
        }

        /// Las `limit` PR mergeadas más recientes que ya son definitivas. El merge
        /// actualiza la PR, así que lo que falta por buscar solo puede haberse
        /// mergeado antes de `oldestUpdate`.
        func visible(_ items: some Sequence<PullRequestItem>, limit: Int) -> [PullRequestItem] {
            let cutoff = isExhausted ? .distantPast : (oldestUpdate ?? .distantFuture)
            return Array(items.filter { $0.date >= cutoff }.sorted { $0.date > $1.date }.prefix(limit))
        }
    }

    /// `author` nil busca las de todos los autores.
    static func query(owner: String, repository: String, base: String, author: String?, before: Date?) -> String {
        // `Progress` necesita las más recientes primero: en GraphQL el orden va en la búsqueda.
        var terms = ["is:pr", "is:merged", "repo:\(owner)/\(repository)", "base:\(quoted(base))"]
        if let author { terms.append("author:\(author)") }
        terms.append("sort:updated-desc")
        if let before { terms.append("updated:<\(format(before))") }
        return terms.joined(separator: " ")
    }

    /// Instante exacto en UTC con desfase explícito, como pide la sintaxis de GitHub.
    static func format(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'+00:00'"
        return formatter.string(from: date)
    }

    /// Entre comillas si la rama lleva caracteres que la búsqueda partiría.
    static func quoted(_ branch: String) -> String {
        branch.contains(where: { $0.isWhitespace || $0 == ":" }) ? "\"\(branch)\"" : branch
    }

    static func startOfMonth(_ date: Date, calendar: Calendar = .current) -> Date {
        calendar.dateInterval(of: .month, for: date)!.start
    }

}

/// Error de una respuesta GraphQL.
struct GraphQLErrorMessage: Decodable {
    let message: String
    let type: String?
}

struct GraphQLPageInfo: Decodable {
    let hasNextPage: Bool
    let endCursor: String?
}

/// Conexión GraphQL: los campos que la consulta no pide quedan en nil.
struct GraphQLConnection<Node: Decodable>: Decodable {
    let totalCount: Int?
    let pageInfo: GraphQLPageInfo?
    let nodes: [Node?]?

    var items: [Node] { (nodes ?? []).compactMap { $0 } }
    var hasMore: Bool { pageInfo?.hasNextPage ?? false }

    /// Cursor de la página siguiente, solo si esta llegó llena: una página con
    /// menos elementos (o vacía) indica que ya no hay más.
    func nextCursor(pageSize: Int) -> String? {
        guard (nodes ?? []).count >= pageSize else { return nil }
        return pageInfo?.endCursor
    }
}

/// Autor GraphQL. Los bots llegan sin el sufijo «[bot]» que usa REST; se
/// añade para que las reglas (p. ej. `dependabot[bot]`) sigan funcionando.
struct GraphQLActor: Decodable {
    let login: String
    let typename: String?
    let name: String?

    enum CodingKeys: String, CodingKey {
        case login, name
        case typename = "__typename"
    }

    var user: GitHubUser {
        let isBot = typename == "Bot"
        let restLogin = isBot && !login.lowercased().hasSuffix("[bot]") ? login + "[bot]" : login
        return GitHubUser(login: restLogin, type: typename, name: name)
    }
}

/// Una PR abierta tal como la devuelve `GitHubClient.openPullRequestsQuery`.
struct GraphQLPullRequest: Decodable {
    struct Name: Decodable { let name: String }
    struct RequestedReviewer: Decodable { let login: String? }
    struct ReviewRequest: Decodable { let requestedReviewer: RequestedReviewer? }
    struct CommitRef: Decodable { let oid: String }
    struct Review: Decodable {
        let author: GraphQLActor?
        let state: String
        let submittedAt: Date?
        let body: String?
        let url: URL?
        let commit: CommitRef?
    }
    struct DatabaseId: Decodable { let databaseId: Int? }
    struct Comment: Decodable {
        let databaseId: Int?
        let author: GraphQLActor?
        let url: URL?
        let createdAt: Date?
        let replyTo: DatabaseId?
    }
    struct Thread: Decodable {
        let isResolved: Bool
        let comments: GraphQLConnection<Comment>?
    }
    struct Rollup: Decodable { let state: String }
    struct Commit: Decodable { let statusCheckRollup: Rollup? }
    struct CommitNode: Decodable { let commit: Commit? }

    let number: Int
    let title: String
    let state: String
    let createdAt: Date
    let updatedAt: Date?
    let url: URL
    let isDraft: Bool
    let additions: Int?
    let deletions: Int?
    let changedFiles: Int?
    let mergeable: String?
    let mergeStateStatus: String?
    let headRefOid: String?
    let author: GraphQLActor?
    let labels: GraphQLConnection<Name>?
    let milestone: GitHubMilestone?
    let reviewRequests: GraphQLConnection<ReviewRequest>?
    let reviews: GraphQLConnection<Review>?
    let comments: GraphQLConnection<Comment>?
    let reviewThreads: GraphQLConnection<Thread>?
    let commits: GraphQLConnection<CommitNode>?
    /// Solo los pide la búsqueda de mergeadas (`mergedPullRequestsQuery`).
    let mergedAt: Date?
    let mergedBy: GraphQLActor?
    let baseRefName: String?

    /// `statusCheckRollup` junta commit statuses y check runs.
    static func ciStatus(rollupState: String?) -> CIStatus? {
        switch rollupState {
        case "SUCCESS": .success
        case "FAILURE": .failure
        case "ERROR": .error
        case "PENDING", "EXPECTED": .pending
        default: nil
        }
    }

    /// Equivalente al `mergeable_state` de REST («dirty», «clean», «behind»…).
    static func mergeableState(mergeStateStatus: String?, mergeable: String?) -> String? {
        if mergeable == "CONFLICTING" { return "dirty" }
        return mergeStateStatus?.lowercased()
    }

    var rollupState: String? {
        commits?.items.last?.commit?.statusCheckRollup?.state
    }

    var pullRequest: PullRequest {
        PullRequest(
            number: number,
            title: title,
            // REST solo distingue «open» y «closed»: una PR mergeada está «closed».
            state: state == "MERGED" ? "closed" : state.lowercased(),
            createdAt: createdAt,
            updatedAt: updatedAt,
            user: author?.user ?? GitHubUser(login: "ghost", type: nil),
            htmlUrl: url,
            draft: isDraft,
            additions: additions,
            deletions: deletions,
            changedFiles: changedFiles,
            mergeableState: Self.mergeableState(mergeStateStatus: mergeStateStatus, mergeable: mergeable),
            head: headRefOid.map(PullHead.init(sha:)),
            labels: labels?.items.map { GitHubLabel(name: $0.name) } ?? [],
            milestone: milestone,
            requestedReviewers: reviewRequests?.items.compactMap { request in
                request.requestedReviewer?.login.map { GitHubUser(login: $0, type: "User") }
            },
            ciStatus: Self.ciStatus(rollupState: rollupState),
            mergedAt: mergedAt,
            mergedBy: mergedBy?.user,
            baseRefName: baseRefName
        )
    }

    var reviewList: [GitHubReview] {
        (reviews?.items ?? []).map { review in
            GitHubReview(
                user: review.author?.user,
                state: review.state,
                submittedAt: review.submittedAt,
                commitId: review.commit?.oid,
                body: review.body,
                htmlUrl: review.url
            )
        }
    }

    var issueComments: [GitHubComment] {
        (comments?.items ?? []).map { comment in
            GitHubComment(user: comment.author?.user, htmlUrl: comment.url, createdAt: comment.createdAt)
        }
    }

    /// Comentarios en línea, sacados de los hilos de review.
    var inlineComments: [GitHubComment] {
        (reviewThreads?.items ?? []).flatMap { thread in
            (thread.comments?.items ?? []).map { comment in
                GitHubComment(
                    id: comment.databaseId,
                    inReplyToId: comment.replyTo?.databaseId,
                    user: comment.author?.user,
                    htmlUrl: comment.url,
                    createdAt: comment.createdAt
                )
            }
        }
    }

    var threads: [ReviewThreadInfo] {
        (reviewThreads?.items ?? []).map { thread in
            let root = thread.comments?.items.first?.author
            return ReviewThreadInfo(
                rootAuthorLogin: root?.user.login,
                rootAuthorIsBot: root?.typename == "Bot",
                isResolved: thread.isResolved,
                commentCount: thread.comments?.totalCount ?? thread.comments?.items.count ?? 0
            )
        }
    }

    /// Falso si alguna lista quedó cortada (o no llegó): esas PR se completan por REST.
    var hasCompleteActivity: Bool {
        guard let reviews, let comments, let reviewThreads,
              !reviews.hasMore, !comments.hasMore, !reviewThreads.hasMore else { return false }
        return reviewThreads.items.allSatisfy { thread in
            guard let threadComments = thread.comments else { return false }
            return threadComments.items.count >= (threadComments.totalCount ?? 0)
        }
    }
}

/// Respuesta de una página de PR abiertas.
struct GraphQLPullRequestsResponse: Decodable {
    struct DataPayload: Decodable {
        struct Repository: Decodable {
            let pullRequests: GraphQLConnection<GraphQLPullRequest>
        }
        let repository: Repository?
    }
    let data: DataPayload?
    let errors: [GraphQLErrorMessage]?

    static func decode(_ data: Data) throws -> GraphQLPullRequestsResponse {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Self.self, from: data)
    }
}

/// Respuesta de una página de `search` (o solo su recuento).
struct GraphQLSearchResponse: Decodable {
    struct DataPayload: Decodable {
        struct Search: Decodable {
            let issueCount: Int
            let pageInfo: GraphQLPageInfo?
            let nodes: [GraphQLPullRequest?]?

            var connection: GraphQLConnection<GraphQLPullRequest> {
                GraphQLConnection(totalCount: issueCount, pageInfo: pageInfo, nodes: nodes)
            }
        }
        let search: Search?
    }
    let data: DataPayload?
    let errors: [GraphQLErrorMessage]?

    static func decode(_ data: Data) throws -> GraphQLSearchResponse {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Self.self, from: data)
    }
}

extension PullRequestItem {
    /// Fila de «Mergeadas»: cualquier PR mergeada, la haya aprobado
    /// `login` o no (la columna «Approve» indica si la aprobó).
    static func merged(
        pull: PullRequest,
        repository: String,
        login: String,
        reviews: [GitHubReview],
        issueComments: [GitHubComment],
        inlineComments: [GitHubComment],
        threads: [ReviewThreadInfo]
    ) -> PullRequestItem {
        let approvalDate = latestRecentApproval(in: reviews, by: login, since: .distantPast)
        return PullRequestItem(
            pullRequest: pull,
            repository: repository,
            currentUserLogin: login,
            hasMyActivity: false,
            hasMyComments: hasComments(
                by: login, reviews: reviews, issueComments: issueComments, inlineComments: inlineComments
            ),
            latestMyCommentUrl: latestCommentURL(
                by: login, reviews: reviews, issueComments: issueComments, inlineComments: inlineComments
            ),
            myApprovalStatus: myApprovalStatus(in: reviews, by: login, currentHead: nil),
            findings: PullRequestFindings.summarize(threads: threads, pullRequestAuthor: pull.user.login),
            myComments: PullRequestFindings.summarizeMine(threads: threads, login: login),
            approvalDate: approvalDate,
            humanReviewCount: 0,
            hasCurrentHeadReviewByMe: false,
            changesRequestedOnCurrentHead: false,
            hasFixesAfterReview: false,
            hasOtherCurrentHeadApproval: false,
            isReviewRequested: false
        )
    }

    /// Calcula los indicadores de una PR abierta a partir de su actividad.
    /// `threads` se usa solo si la PR va en Comentadas o es mía (`needsFindings`).
    static func open(
        pull: PullRequest,
        repository: String,
        login: String,
        reviews pullReviews: [GitHubReview],
        issueComments conversation: [GitHubComment],
        inlineComments codeComments: [GitHubComment],
        threads: [ReviewThreadInfo]
    ) -> PullRequestItem {
        let isMe = { (user: GitHubUser?) in user?.login.caseInsensitiveCompare(login) == .orderedSame }
        let hasActivity = pullReviews.contains { isMe($0.user) }
            || conversation.contains { isMe($0.user) }
            || codeComments.contains { isMe($0.user) }
        let hasMyComments = hasComments(
            by: login, reviews: pullReviews, issueComments: conversation, inlineComments: codeComments
        )
        let latestMyCommentUrl = latestCommentURL(
            by: login, reviews: pullReviews, issueComments: conversation, inlineComments: codeComments
        )
        let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: .now)!
        let approvalDate = latestRecentApproval(in: pullReviews, by: login, since: cutoff)
        let humans = pullReviews.filter {
            guard let user = $0.user,
                  user.login.caseInsensitiveCompare(pull.user.login) != .orderedSame else { return false }
            return user.type != "Bot" && !user.login.hasSuffix("[bot]")
        }
        let currentHead = pull.head?.sha
        let approvalStatus = myApprovalStatus(in: pullReviews, by: login, currentHead: currentHead)
        let needsFindings = needsFindings(
            for: pull, login: login,
            hasMyActivity: hasActivity, hasMyComments: hasMyComments, myApprovalStatus: approvalStatus
        )
        let findings = needsFindings
            ? PullRequestFindings.summarize(threads: threads, pullRequestAuthor: pull.user.login)
            : nil
        let myComments = needsFindings
            ? PullRequestFindings.summarizeMine(threads: threads, login: login)
            : nil
        let latestMyReview = pullReviews
            .filter { isMe($0.user) && $0.submittedAt != nil }
            .max { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
        let latestHumanReview = humans
            .filter { $0.submittedAt != nil }
            .max { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
        let latestMyReviewIsCurrent = latestMyReview?.commitId != nil
            && latestMyReview?.commitId == currentHead
        let hasCurrentHeadReviewByMe = latestMyReviewIsCurrent
            && ["APPROVED", "COMMENTED"].contains(latestMyReview?.state ?? "")
        let changesRequestedOnCurrentHead = currentHead != nil && humans.contains {
            $0.state == "CHANGES_REQUESTED" && $0.commitId == currentHead
        }
        let hasFixesAfterReview = currentHead != nil
            && latestHumanReview?.commitId != nil
            && latestHumanReview?.commitId != currentHead
        let hasOtherCurrentHeadApproval = humans.contains {
            $0.state == "APPROVED" && $0.commitId != nil && $0.commitId == currentHead && !isMe($0.user)
        }
        return PullRequestItem(
            pullRequest: pull,
            repository: repository,
            currentUserLogin: login,
            hasMyActivity: hasActivity,
            hasMyComments: hasMyComments,
            latestMyCommentUrl: latestMyCommentUrl,
            myApprovalStatus: approvalStatus,
            findings: findings,
            myComments: myComments,
            approvers: currentApprovers(in: pullReviews, excluding: pull.user.login),
            approverNames: Dictionary(
                pullReviews.compactMap { review in
                    review.user.flatMap { user in user.name.map { (user.login, $0) } }
                },
                uniquingKeysWith: { _, last in last }
            ),
            approvalDate: approvalDate,
            humanReviewCount: Set(humans.compactMap { $0.user?.login.lowercased() }).count,
            hasCurrentHeadReviewByMe: hasCurrentHeadReviewByMe,
            changesRequestedOnCurrentHead: changesRequestedOnCurrentHead,
            hasFixesAfterReview: hasFixesAfterReview,
            hasOtherCurrentHeadApproval: hasOtherCurrentHeadApproval,
            isReviewRequested: pull.requestedReviewers?.contains { isMe($0) } ?? false
        )
    }
}

private struct GraphQLReviewThreadsResponse: Decodable {
    struct DataPayload: Decodable {
        struct Repository: Decodable {
            struct PullRequestNode: Decodable {
                struct Connection: Decodable {
                    struct PageInfo: Decodable {
                        let hasNextPage: Bool
                        let endCursor: String?
                    }
                    struct ThreadNode: Decodable {
                        struct CommentsConnection: Decodable {
                            struct CommentNode: Decodable {
                                struct Author: Decodable {
                                    let login: String
                                    let typename: String?

                                    enum CodingKeys: String, CodingKey {
                                        case login
                                        case typename = "__typename"
                                    }
                                }
                                let author: Author?
                            }
                            let totalCount: Int
                            let nodes: [CommentNode?]
                        }
                        let isResolved: Bool
                        let comments: CommentsConnection
                    }
                    let pageInfo: PageInfo
                    let nodes: [ThreadNode?]
                }
                let reviewThreads: Connection
            }
            let pullRequest: PullRequestNode?
        }
        let repository: Repository?
    }
    let data: DataPayload?
    let errors: [GraphQLErrorMessage]?
}

/// GitHub corta con un 502 o un 504 las consultas GraphQL que tardan demasiado:
/// la misma página se reintenta pidiendo menos PR.
enum GraphQLPageSize {
    static let fallbacks = [5]

    /// Devuelve el resultado y el tamaño con el que funcionó, para seguir con él.
    static func retryingOnTimeout<T>(
        startingAt size: Int,
        _ request: (Int) async throws -> T
    ) async throws -> (T, Int) {
        var size = size
        while true {
            do {
                return (try await request(size), size)
            } catch GitHubError.server(let details) where [502, 504].contains(details.statusCode) {
                guard let smaller = fallbacks.first(where: { $0 < size }) else {
                    throw GitHubError.server(details)
                }
                size = smaller
            }
        }
    }
}

struct GitHubClient: Sendable {
    let token: String
    let baseURL: URL
    /// Los tests la sustituyen por una con respuestas simuladas.
    var session = URLSession.shared
    private static let maxConcurrentPulls = 6
    /// PR por consulta GraphQL. Mientras una página llegue llena se pide la
    /// siguiente; una página con menos (o vacía) indica que no hay más.
    static let pullRequestsPageSize = 10

    func currentUser() async throws -> GitHubUser {
        try await get("/user")
    }

    func load(
        owner: String,
        repository: String,
        onPage: @MainActor ([PullRequestItem], Int) -> Void = { _, _ in }
    ) async throws -> (login: String, items: [PullRequestItem]) {
        let login = try await currentUser().login
        let fullName = "\(owner)/\(repository)"
        // Solo PR abiertas: las aprobadas (también cerradas) se cargan aparte, mes a mes.
        var items: [PullRequestItem] = []
        var cursor: String? = nil
        var pageSize = Self.pullRequestsPageSize
        repeat {
            let page: (connection: GraphQLConnection<GraphQLPullRequest>, partialError: String?)
            (page, pageSize) = try await GraphQLPageSize.retryingOnTimeout(startingAt: pageSize) { size in
                try await fetchOpenPullRequests(owner: owner, repository: repository, cursor: cursor, pageSize: size)
            }
            var incomplete: [PullRequest] = []
            for node in page.connection.items {
                var pull = node.pullRequest
                if pull.ciStatus == nil, let partialError = page.partialError {
                    pull.ciError = partialError
                }
                if node.hasCompleteActivity {
                    items.append(PullRequestItem.open(
                        pull: pull, repository: fullName, login: login,
                        reviews: node.reviewList, issueComments: node.issueComments,
                        inlineComments: node.inlineComments, threads: node.threads
                    ))
                } else {
                    incomplete.append(pull)
                }
            }
            // PR con más actividad de la que trae la consulta: se completan por REST.
            items += try await forEachConcurrently(incomplete) { pull in
                try await loadActivity(of: pull, owner: owner, repository: repository, login: login)
            }
            await onPage(items, max(page.connection.totalCount ?? 0, items.count))
            cursor = page.connection.nextCursor(pageSize: pageSize)
        } while cursor != nil
        return (login, items.sorted { $0.pullRequest.createdAt < $1.pullRequest.createdAt })
    }

    /// Lo que se pide de cada PR, abierta o aprobada: datos básicos, reviews,
    /// comentarios e hilos (con `isResolved`).
    static let activityFragment = """
    fragment Activity on PullRequest {
      number title state createdAt updatedAt url isDraft baseRefName
      author { login __typename }
      labels(first: 100) { nodes { name } }
      milestone { title }
      reviews(first: 100) {
        pageInfo { hasNextPage endCursor }
        nodes { author { login __typename ... on User { name } } state submittedAt body url commit { oid } }
      }
      comments(first: 100) {
        pageInfo { hasNextPage endCursor }
        nodes { author { login __typename } url createdAt }
      }
      reviewThreads(first: 50) {
        pageInfo { hasNextPage endCursor }
        nodes {
          isResolved
          comments(first: 20) {
            totalCount
            nodes {
              databaseId url createdAt
              author { login __typename }
              replyTo { databaseId }
            }
          }
        }
      }
    }
    """

    /// Consulta GraphQL de solo lectura: una página de PR abiertas con su
    /// actividad, tamaño, conflictos, reviews solicitadas y el CI del último commit.
    static func openPullRequestsQuery(pageSize: Int) -> String { """
    query($owner: String!, $name: String!, $cursor: String) {
      repository(owner: $owner, name: $name) {
        pullRequests(states: OPEN, first: \(pageSize), after: $cursor,
                     orderBy: {field: CREATED_AT, direction: ASC}) {
          totalCount
          pageInfo { hasNextPage endCursor }
          nodes {
            ...Activity
            additions deletions changedFiles
            mergeable mergeStateStatus headRefOid
            reviewRequests(first: 100) { nodes { requestedReviewer { ... on User { login } } } }
            commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
          }
        }
      }
    }
    """ + activityFragment }

    /// Consulta GraphQL de solo lectura: una página de `pageSize`
    /// PR de la búsqueda de mergeadas (`MergedSearch.query`), con su actividad,
    /// quién la mergeó y cuándo. Se pagina con `updated:<` en la búsqueda, no con cursor.
    static func mergedPullRequestsQuery(pageSize: Int) -> String { """
    query($query: String!) {
      search(query: $query, type: ISSUE, first: \(pageSize)) {
        issueCount
        nodes { ... on PullRequest { ...Activity mergedAt mergedBy { login __typename } } }
      }
    }
    """ + activityFragment }

    private func fetchOpenPullRequests(
        owner: String,
        repository: String,
        cursor: String?,
        pageSize: Int
    ) async throws -> (connection: GraphQLConnection<GraphQLPullRequest>, partialError: String?) {
        var variables: [String: Any] = ["owner": owner, "name": repository]
        if let cursor { variables["cursor"] = cursor }
        let payload = try JSONSerialization.data(withJSONObject: [
            "query": Self.openPullRequestsQuery(pageSize: pageSize),
            "variables": variables
        ])
        let (data, http) = try await postGraphQL(payload)
        let response = try GraphQLPullRequestsResponse.decode(data)
        guard let connection = response.data?.repository?.pullRequests else {
            let errors = response.errors ?? []
            if errors.contains(where: { $0.type == "NOT_FOUND" }),
               !GitHubError.fromGraphQL(http, message: nil).isRateLimit {
                // La petición REST da el 404 real, con sus cabeceras (scopes del token).
                do {
                    _ = try await send("/repos/\(owner)/\(repository)")
                } catch GitHubError.notFound(let details) {
                    throw GitHubError.repositoryNotFound("\(owner)/\(repository)", details)
                }
            }
            throw GitHubError.fromGraphQL(http, message: errors.first?.message)
        }
        // Datos parciales: GitHub deja en null lo que no pudo leer (p. ej. el CI sin permiso).
        let partialError = response.errors?.first.map { "GitHub no devolvió todos los datos: «\($0.message)»" }
        return (connection, partialError)
    }

    /// Ejecuta `work` para cada PR, con `maxConcurrentPulls` a la vez.
    /// `onEach` recibe cuántas van terminadas.
    private func forEachConcurrently<T: Sendable>(
        _ pulls: [PullRequest],
        onEach: (Int) async -> Void = { _ in },
        _ work: @escaping @Sendable (PullRequest) async throws -> T
    ) async throws -> [T] {
        guard !pulls.isEmpty else { return [] }
        return try await withThrowingTaskGroup(of: T.self, returning: [T].self) { group in
            var nextIndex = 0
            var loaded: [T] = []
            while nextIndex < min(Self.maxConcurrentPulls, pulls.count) {
                let pull = pulls[nextIndex]
                nextIndex += 1
                group.addTask { try await work(pull) }
            }
            while let value = try await group.next() {
                loaded.append(value)
                await onEach(loaded.count)
                if nextIndex < pulls.count {
                    let pull = pulls[nextIndex]
                    nextIndex += 1
                    group.addTask { try await work(pull) }
                }
            }
            return loaded
        }
    }

    /// Actividad de una PR pedida por REST, para las que no cupieron en la consulta GraphQL.
    private func restActivity(
        of number: Int,
        owner: String,
        repository: String
    ) async throws -> (reviews: [GitHubReview], issueComments: [GitHubComment],
                       inlineComments: [GitHubComment], threads: [ReviewThreadInfo]) {
        async let reviewsTask: [GitHubReview] = getAllPages(
            "/repos/\(owner)/\(repository)/pulls/\(number)/reviews?per_page=100"
        )
        async let issueCommentsTask: [GitHubComment] = getAllPages(
            "/repos/\(owner)/\(repository)/issues/\(number)/comments?per_page=100"
        )
        async let inlineCommentsTask: [GitHubComment] = getAllPages(
            "/repos/\(owner)/\(repository)/pulls/\(number)/comments?per_page=100"
        )
        let (reviews, conversation, codeComments) = try await (reviewsTask, issueCommentsTask, inlineCommentsTask)
        let threads = try await reviewThreads(
            owner: owner, repository: repository, number: number, inlineComments: codeComments
        )
        return (reviews, conversation, codeComments, threads)
    }

    /// Completa por REST una PR abierta que no cupo en la consulta GraphQL.
    private func loadActivity(
        of pull: PullRequest,
        owner: String,
        repository: String,
        login: String
    ) async throws -> PullRequestItem {
        let activity = try await restActivity(of: pull.number, owner: owner, repository: repository)
        return PullRequestItem.open(
            pull: pull, repository: "\(owner)/\(repository)", login: login,
            reviews: activity.reviews, issueComments: activity.issueComments,
            inlineComments: activity.inlineComments, threads: activity.threads
        )
    }

    /// Hilos de review. Si GraphQL falla (salvo rate limit o 401) se aproximan
    /// con los comentarios en línea, sin saber si están resueltos.
    private func reviewThreads(
        owner: String,
        repository: String,
        number: Int,
        inlineComments: [GitHubComment]
    ) async throws -> [ReviewThreadInfo] {
        guard !inlineComments.isEmpty else { return [] }
        do {
            return try await fetchReviewThreads(owner: owner, repository: repository, number: number)
        } catch let error as GitHubError where error.isRateLimit || error.isUnauthorized {
            throw error
        } catch {
            return PullRequestFindings.threads(from: inlineComments)
        }
    }

    private func fetchReviewThreads(
        owner: String,
        repository: String,
        number: Int
    ) async throws -> [ReviewThreadInfo] {
        // Consulta GraphQL de solo lectura: la API REST no expone `isResolved` en hilos de review.
        let query = """
        query($owner: String!, $name: String!, $number: Int!, $cursor: String) {
          repository(owner: $owner, name: $name) {
            pullRequest(number: $number) {
              reviewThreads(first: 100, after: $cursor) {
                pageInfo {
                  hasNextPage
                  endCursor
                }
                nodes {
                  isResolved
                  comments(first: 1) {
                    totalCount
                    nodes {
                      author {
                        login
                        __typename
                      }
                    }
                  }
                }
              }
            }
          }
        }
        """
        var threads: [ReviewThreadInfo] = []
        var cursor: String? = nil

        while true {
            var variables: [String: Any] = [
                "owner": owner,
                "name": repository,
                "number": number
            ]
            if let cursor {
                variables["cursor"] = cursor
            }
            let payload = try JSONSerialization.data(withJSONObject: [
                "query": query,
                "variables": variables
            ])
            let (data, http) = try await postGraphQL(payload)
            let response = try JSONDecoder().decode(GraphQLReviewThreadsResponse.self, from: data)
            if let firstError = response.errors?.first, response.data?.repository?.pullRequest == nil {
                throw GitHubError.fromGraphQL(http, message: firstError.message)
            }
            guard let connection = response.data?.repository?.pullRequest?.reviewThreads else {
                break
            }
            for node in connection.nodes.compactMap({ $0 }) {
                let author = node.comments.nodes.compactMap({ $0 }).first?.author
                threads.append(ReviewThreadInfo(
                    rootAuthorLogin: author?.login,
                    rootAuthorIsBot: author?.typename == "Bot",
                    isResolved: node.isResolved,
                    commentCount: node.comments.totalCount
                ))
            }
            if connection.pageInfo.hasNextPage, let nextCursor = connection.pageInfo.endCursor {
                cursor = nextCursor
            } else {
                break
            }
        }
        return threads
    }

    /// Una página de PR mergeadas en `base` (de `author`, o de todos si es nil),
    /// actualizadas antes de `before`. `items` trae las de la página sin las de
    /// `skipping` y `found`, todas las de la página.
    func mergedPullRequests(
        owner: String,
        repository: String,
        login: String,
        base: String,
        author: String?,
        before: Date?,
        skipping: Set<Int>
    ) async throws -> (items: [PullRequestItem], found: [(number: Int, updatedAt: Date)], totalCount: Int) {
        let query = MergedSearch.query(
            owner: owner, repository: repository, base: base, author: author, before: before
        )
        let fullName = "\(owner)/\(repository)"
        let (page, _) = try await GraphQLPageSize.retryingOnTimeout(startingAt: MergedSearch.pageSize) { size in
            try await search(Self.mergedPullRequestsQuery(pageSize: size), variables: ["query": query])
        }

        var items: [PullRequestItem] = []
        var incomplete: [PullRequest] = []
        for node in page.items where !skipping.contains(node.number) {
            if node.hasCompleteActivity {
                items.append(PullRequestItem.merged(
                    pull: node.pullRequest, repository: fullName, login: login,
                    reviews: node.reviewList, issueComments: node.issueComments,
                    inlineComments: node.inlineComments, threads: node.threads
                ))
            } else {
                incomplete.append(node.pullRequest)
            }
        }
        // PR con más actividad de la que trae una página: se completan por REST.
        items += try await forEachConcurrently(incomplete) { pull in
            let activity = try await restActivity(of: pull.number, owner: owner, repository: repository)
            return PullRequestItem.merged(
                pull: pull, repository: fullName, login: login,
                reviews: activity.reviews, issueComments: activity.issueComments,
                inlineComments: activity.inlineComments, threads: activity.threads
            )
        }
        let found = page.items.map { (number: $0.number, updatedAt: $0.updatedAt ?? $0.createdAt) }
        return (items, found, page.totalCount ?? found.count)
    }

    /// Nombres de las ramas `develop` y `release/*` del repositorio (REST, solo lectura).
    func offeredBranches(owner: String, repository: String) async throws -> [String] {
        let branches: [GitHubBranch] = try await getAllPages(
            "/repos/\(owner)/\(repository)/branches?per_page=100"
        )
        return branches.map(\.name).filter(MergedSearch.isOfferedBranch)
    }

    private func search(
        _ graphQLQuery: String,
        variables: [String: Any]
    ) async throws -> GraphQLConnection<GraphQLPullRequest> {
        let payload = try JSONSerialization.data(withJSONObject: [
            "query": graphQLQuery,
            "variables": variables
        ])
        let (data, http) = try await postGraphQL(payload)
        let response = try GraphQLSearchResponse.decode(data)
        guard let search = response.data?.search else {
            throw GitHubError.fromGraphQL(http, message: response.errors?.first?.message)
        }
        return search.connection
    }

    private func postGraphQL(_ body: Data) async throws -> (Data, HTTPURLResponse) {
        guard let url = GitHubAPI.graphQLURL(base: baseURL) else { throw GitHubError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // `mergeStateStatus` fue una vista previa; en GitHub Enterprise Server antiguos aún lo es.
        request.setValue(
            "application/vnd.github+json, application/vnd.github.merge-info-preview+json",
            forHTTPHeaderField: "Accept"
        )
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GitHubError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw GitHubError.from(http, body: data)
        }
        return (data, http)
    }

    private func send(_ path: String) async throws -> (Data, HTTPURLResponse) {
        guard let url = GitHubAPI.url(for: path, base: baseURL) else { throw GitHubError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GitHubError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw GitHubError.from(http, body: data)
        }
        return (data, http)
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        let (data, http) = try await send(path)
        return try GitHubResponse.decode(T.self, from: data, http: http)
    }

    private func getAllPages<T: Decodable>(_ path: String) async throws -> [T] {
        var nextPath: String? = path
        var values: [T] = []
        while let currentPath = nextPath {
            let (page, link): ([T], String?) = try await getPage(currentPath)
            values.append(contentsOf: page)
            nextPath = link
        }
        return values
    }

    private func getPage<T: Decodable>(_ path: String) async throws -> ([T], String?) {
        let (data, http) = try await send(path)
        return (try GitHubResponse.decode([T].self, from: data, http: http), nextPage(http))
    }

    private func nextPage(_ http: HTTPURLResponse) -> String? {
        let links = (http.value(forHTTPHeaderField: "Link") ?? "").components(separatedBy: ",")
        return links.first { $0.contains("rel=\"next\"") }
            .flatMap { $0.firstMatch(of: /<([^>]+)>/)?.1 }
            .map(String.init)
    }
}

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
