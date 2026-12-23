import Combine
import SwiftUI

enum AppPhase: Equatable {
    case starting, setup, loading, ready

    /// Fase tras un fallo de carga: un 401 o no tener datos lleva a la pantalla
    /// de conexión; con datos ya cargados se mantiene la app con el aviso.
    static func afterFailure(_ error: Error, hasLoadedData: Bool) -> AppPhase {
        if (error as? GitHubError)?.isUnauthorized == true { return .setup }
        return hasLoadedData ? .ready : .setup
    }
}

@MainActor
final class ReviewDeskModel: ObservableObject {
    @Published private(set) var phase: AppPhase = .starting
    /// Pestaña activa. Está aquí, y no en la vista, porque también la cambia el menú.
    @Published var section = ReviewSection.candidates
    @Published var isShowingSettings = false
    @Published var isWindowOpen = false
    @Published private(set) var pullRequests: [PullRequestItem] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isVerifying = false
    @Published private(set) var hasStoredToken = false
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isRefreshingInBackground = false
    /// Fallo de la última actualización automática; los datos siguen siendo los de antes.
    @Published private(set) var backgroundError: String?
    /// Emite justo antes de que una actualización automática cambie las PR.
    let backgroundWillChange = PassthroughSubject<Void, Never>()
    /// Muestra un aviso; la app pone aquí las notificaciones de macOS.
    var notify: (ReviewNotice) -> Void = { _ in }
    private var news = ReviewNews()
    private var autoRefresh = AutoRefresh()
    private var backgroundTask: Task<Void, Never>?
    @Published private(set) var progress: (done: Int, total: Int)?
    @Published var errorMessage: String? {
        didSet { errorDetails = nil }
    }
    @Published private(set) var errorDetails: String?
    @Published private(set) var notice: String?
    @Published var candidateFilter: CandidateFilter { didSet { saveFilters() } }
    @Published var commentedFilter: CandidateFilter { didSet { saveFilters() } }
    @Published var mineFilter: CandidateFilter { didSet { saveFilters() } }
    @Published var approvedFilter: CandidateFilter { didSet { saveFilters() } }
    /// Repositorio al que pertenecen los filtros, o nil si aún no hay ninguno.
    private var filtersRepository: String?
    /// URL de las PR que ya he abierto desde la app, como los enlaces visitados.
    @Published private(set) var visitedPullRequests: Set<String>
    /// Rama base de «Mergeadas». Cambiarla vuelve a cargar la lista.
    @Published var mergedBase: String {
        didSet {
            if mergedBase != oldValue { resetMerged() }
            saveFilters()
        }
    }
    /// Autor de las PR mergeadas; por defecto, el usuario conectado.
    @Published var mergedAuthor: MergedAuthor {
        didSet {
            if mergedAuthor != oldValue { resetMerged() }
            saveFilters()
        }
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
    /// Repositorio que se está viendo. Las PR, los filtros y todo lo demás son solo suyos.
    @Published private(set) var repository: RepositoryName?
    /// El elegido en el selector, si no es el de Ajustes. No se guarda: al abrir la app
    /// se empieza siempre por el de Ajustes. Deja de valer si cambia la conexión.
    private var selection: (repository: RepositoryName, configuredKey: String)?
    /// Se ha usado el selector: si un repositorio falla, se debe poder elegir otro.
    private var hasSwitchedRepository = false
    /// Repositorios que ofrece el selector; se piden al abrirlo.
    @Published private(set) var repositories: [RepositoryName] = []
    @Published private(set) var isLoadingRepositories = false
    @Published private(set) var repositoriesError: String?
    /// Servidor del que se han leído todos los `repositories`, o nil si falta alguno.
    private var repositoriesServer: URL?
    /// Actividad de la última carga, para pedir solo la que cambie.
    private var activityCache = ActivityCache()
    /// Token leído una sola vez del Llavero por ejecución, para no repetir
    /// diálogos de acceso. Nunca se registra ni se muestra.
    private var token: String?
    private var tokenRejected = false
    private var keychainReadFailed = false

    private let defaults: UserDefaults
    private let session: URLSession

    /// Los tests pasan sus propios ajustes, una sesión simulada y un token de prueba.
    init(defaults: UserDefaults = .standard, session: URLSession = .shared, token: String? = nil) {
        self.defaults = defaults
        self.session = session
        self.token = token
        visitedPullRequests = Set(defaults.stringArray(forKey: SettingsKey.visitedPullRequests) ?? [])
        filtersRepository = try? ConnectionSettings.load(from: defaults).key
        let filters = SavedFilters.load(for: filtersRepository ?? "", from: defaults)
        candidateFilter = filters.candidates
        commentedFilter = filters.commented
        mineFilter = filters.mine
        approvedFilter = filters.approved
        mergedBase = filters.mergedBase
        mergedAuthor = filters.mergedAuthor
    }

    private func saveFilters() {
        guard let filtersRepository else { return }
        SavedFilters(
            repository: filtersRepository,
            mine: mineFilter, commented: commentedFilter, candidates: candidateFilter, approved: approvedFilter,
            mergedBase: mergedBase, mergedAuthor: mergedAuthor
        ).save(to: defaults)
    }

    /// Los filtros son de un repositorio: con otro vuelven a sus valores por defecto.
    private func resetFilters(for repository: String) {
        filtersRepository = repository
        let filters = SavedFilters(repository: repository)
        candidateFilter = filters.candidates
        commentedFilter = filters.commented
        mineFilter = filters.mine
        approvedFilter = filters.approved
        mergedBase = filters.mergedBase
        mergedAuthor = filters.mergedAuthor
    }

    /// Conexión de Ajustes, con el repositorio elegido en el selector si lo hay.
    private func activeSettings() throws -> ConnectionSettings {
        let configured = try ConnectionSettings.load(from: defaults)
        guard let selection, selection.configuredKey == configured.key else { return configured }
        return ConnectionSettings(
            baseURL: configured.baseURL, owner: selection.repository.owner, repository: selection.repository.name
        )
    }

    /// El de Ajustes, con el que se abre la app.
    var configuredRepository: RepositoryName? { try? ConnectionSettings.load(from: defaults).name }

    /// La carga del repositorio falló antes de traer nada: no es que no tenga PR.
    var hasFailedToLoad: Bool {
        !isLoading && pullRequests.isEmpty && lastUpdated == nil && errorMessage != nil
    }

    /// Los atajos del menú solo sirven con las PR a la vista y nada que las tape.
    var allowsCommands: Bool {
        isWindowOpen && phase == .ready && !isLoading && !isShowingSettings
    }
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
        startAutoRefresh()
        readStoredToken()
        guard token != nil else {
            phase = .setup
            return
        }
        await refresh()
    }

    /// Comprueba cada poco si toca actualizar, mientras la app esté abierta.
    private func startAutoRefresh() {
        Task { [weak self] in
            while true {
                try? await Task.sleep(for: AutoRefresh.checkInterval)
                guard let self else { return }
                await self.refreshInBackgroundIfDue()
            }
        }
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
        useConfiguredRepository()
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
            settings = try ConnectionSettings.load(from: defaults)
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
        isVerifying = true
        errorMessage = nil
        do {
            _ = try await GitHubClient(token: candidate, baseURL: settings.baseURL, session: session).currentUser()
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
        clearLoadedData()
        clearRepositories()
        useConfiguredRepository()
        await refresh()
        return phase == .ready && errorMessage == nil
    }

    func deleteToken() {
        do {
            try KeychainTokenStore.delete()
            backgroundTask?.cancel()
            token = nil
            hasStoredToken = false
            tokenRejected = false
            keychainReadFailed = false
            clearLoadedData()
            clearRepositories()
            useConfiguredRepository()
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

    /// PR que hay en una pestaña, sin contar los filtros activos. «Mergeadas» no
    /// tiene total: se carga por partes.
    func count(in section: ReviewSection) -> Int? {
        switch section {
        case .commented: pullRequests.filter(\.belongsInCommented).count
        case .mine: pullRequests.filter(\.belongsInMine).count
        case .candidates: pullRequests.filter(\.isCandidate).count
        case .approved: nil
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
              let settings = try? activeSettings(),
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
        let client = GitHubClient(token: token, baseURL: settings.baseURL, session: session)
        if offeredBranchesRepository != settings.key {
            // Solo sirve para el desplegable: si falla, se ofrecen las demás ramas.
            let branches = (try? await client.offeredBranches(
                owner: settings.owner, repository: settings.repository
            )) ?? []
            // Antes de guardarlas: pueden ser ya de otro repositorio.
            guard generation == mergedGeneration else { return }
            offeredBranchesRepository = settings.key
            offeredBranches = branches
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

    /// Cambia el repositorio que se ve: borra los datos del anterior y carga los suyos.
    func selectRepository(_ chosen: RepositoryName) async {
        guard phase == .ready, !isBusy, chosen != repository,
              let configured = try? ConnectionSettings.load(from: defaults) else { return }
        selection = chosen == configured.name ? nil : (chosen, configured.key)
        hasSwitchedRepository = true
        // Antes de esperar a nada: con el nombre nuevo no se deben ver las PR del anterior.
        clearLoadedData()
        repository = chosen
        await refresh()
    }

    /// Conectar abre siempre el repositorio escrito en el formulario.
    private func useConfiguredRepository() {
        selection = nil
        hasSwitchedRepository = false
    }

    /// Pide los repositorios del selector, una vez por servidor y token.
    func loadRepositories() async {
        guard !isLoadingRepositories, let token, !tokenRejected,
              let server = try? activeSettings().baseURL, repositoriesServer != server else { return }
        isLoadingRepositories = true
        repositoriesError = nil
        repositories = []
        defer { isLoadingRepositories = false }
        do {
            try await GitHubClient(token: token, baseURL: server, session: session).repositories { names in
                if token == self.token { repositories = names }
            }
            if token == self.token { repositoriesServer = server }
        } catch {
            if token == self.token, !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                repositoriesError = error.localizedDescription
            }
        }
    }

    private func clearRepositories() {
        repositories = []
        repositoriesServer = nil
        repositoriesError = nil
    }

    /// Olvida todo lo que se ha leído de GitHub: con otro repositorio, token o usuario
    /// no se puede reutilizar nada.
    private func clearLoadedData() {
        pullRequests = []
        news = ReviewNews()
        activityCache = ActivityCache()
        lastUpdated = nil
        backgroundError = nil
        offeredBranches = []
        offeredBranchesRepository = nil
        resetMerged()
        loadedRepository = nil
    }

    func refresh() async {
        guard let token, !tokenRejected else {
            phase = .setup
            return
        }
        guard !isLoading else { return }
        isLoading = true
        // La manual manda: la automática se descarta antes de empezar.
        backgroundTask?.cancel()
        await backgroundTask?.value
        errorMessage = nil
        notice = nil
        progress = nil
        defer {
            isLoading = false
            progress = nil
        }
        let settings: ConnectionSettings
        do {
            settings = try activeSettings()
        } catch {
            errorMessage = error.localizedDescription
            phase = .setup
            return
        }
        let activeRepository = settings.key
        repository = settings.name
        if let loadedRepository, loadedRepository != activeRepository {
            clearLoadedData()
        }
        if filtersRepository != activeRepository { resetFilters(for: activeRepository) }
        if pullRequests.isEmpty { phase = .loading }
        do {
            let client = GitHubClient(token: token, baseURL: settings.baseURL, session: session)
            let result = try await client.load(
                owner: settings.owner,
                repository: settings.repository,
                cache: activityCache,
                onPage: { [weak self] loaded, total in
                    self?.show(partial: loaded, total: total, repository: activeRepository)
                }
            )
            // «Mergeadas» no se pide aquí: se carga al abrir su pestaña.
            resetMerged()
            login = result.login
            activityCache = result.cache
            let rules = ReviewRules.load(from: defaults)
            pullRequests = result.items.map { $0.with(rules: rules) }
            news.markSeen(pullRequests)
            reconcileCandidateFilter()
            loadedRepository = activeRepository
            lastUpdated = .now
            backgroundError = nil
            autoRefresh.record(nil, at: .now)
            phase = .ready
        } catch {
            autoRefresh.record(error, at: .now)
            if (error as? GitHubError)?.isUnauthorized == true { tokenRejected = true }
            errorMessage = error.localizedDescription
            errorDetails = ErrorReport.details(for: error)
            phase = AppPhase.afterFailure(error, hasLoadedData: !pullRequests.isEmpty || hasSwitchedRepository)
        }
    }

    /// Actualiza sin bloquear la ventana si ha pasado el intervalo y no hay nada
    /// que pueda interferir. No toca los filtros ni «Mergeadas» y, si falla,
    /// conserva las PR que ya se ven.
    func refreshInBackgroundIfDue(now: Date = .now) async {
        guard autoRefresh.isDue(everyMinutes: AutoRefresh.minutes(from: defaults), at: now),
              phase == .ready, !isBusy, !isShowingSettings, backgroundTask == nil,
              let token, !tokenRejected,
              let settings = try? activeSettings(),
              loadedRepository == settings.key else { return }
        isRefreshingInBackground = true
        let task = Task { await refreshInBackground(token: token, settings: settings, startedAt: now) }
        backgroundTask = task
        await task.value
        backgroundTask = nil
        isRefreshingInBackground = false
    }

    private func refreshInBackground(token: String, settings: ConnectionSettings, startedAt now: Date) async {
        do {
            let client = GitHubClient(token: token, baseURL: settings.baseURL, session: session)
            let result = try await client.load(
                owner: settings.owner, repository: settings.repository, cache: activityCache
            )
            // Cancelada por una carga manual o por eliminar el token: sus datos ya no valen.
            guard !Task.isCancelled else { return }
            let rules = ReviewRules.load(from: defaults)
            backgroundWillChange.send()
            login = result.login
            activityCache = result.cache
            pullRequests = result.items.map { $0.with(rules: rules) }
            lastUpdated = now
            backgroundError = nil
            autoRefresh.record(nil, at: now)
            // Se apuntan aunque estén desactivados, para no avisar de golpe al activarlos.
            let notices = news.take(from: pullRequests)
            if defaults.bool(forKey: SettingsKey.sendsNotifications) { notices.forEach(notify) }
        } catch {
            guard !Task.isCancelled else { return }
            backgroundError = error.localizedDescription
            autoRefresh.record(error, at: now)
        }
    }

    /// Pinta los lotes recibidos sin esperar al resto. Al actualizar, las PR que
    /// ya estaban se conservan hasta que la carga termina.
    private func show(partial items: [PullRequestItem], total: Int, repository: String) {
        progress = (items.count, total)
        guard !items.isEmpty else { return }
        let rules = ReviewRules.load(from: defaults)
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
        defaults.set(Array(visitedPullRequests), forKey: SettingsKey.visitedPullRequests)
    }

    func unmarkVisited(_ url: URL) {
        guard visitedPullRequests.remove(url.absoluteString) != nil else { return }
        defaults.set(Array(visitedPullRequests), forKey: SettingsKey.visitedPullRequests)
    }

    func applyRules() {
        let rules = ReviewRules.load(from: defaults)
        guard pullRequests.contains(where: { $0.rules != rules }) else { return }
        pullRequests = pullRequests.map { $0.with(rules: rules) }
        // Las que aparecen por cambiar una regla no son novedades.
        news.markSeen(pullRequests)
        reconcileCandidateFilter()
    }
}
