import Foundation

/// Filtros y orden de cada pestaña, que se recuerdan al cerrar la app. Son de un
/// solo repositorio: con otro se empieza por los valores por defecto.
struct SavedFilters: Codable, Equatable {
    /// `ConnectionSettings.key` del repositorio en el que se eligieron.
    var repository: String
    var mine = CandidateFilter.mineDefault
    var commented = CandidateFilter.commentedDefault
    var candidates = CandidateFilter()
    var approved = CandidateFilter.approvedDefault
    var mergedBase = MergedSearch.defaultBaseBranch
    var mergedAuthor = MergedAuthor.currentUser

    /// Los guardados para `repository`, o los valores por defecto si no hay, son de
    /// otro repositorio o no se pueden leer.
    static func load(for repository: String, from defaults: UserDefaults) -> SavedFilters {
        guard let data = defaults.data(forKey: SettingsKey.savedFilters),
              var saved = try? JSONDecoder().decode(SavedFilters.self, from: data),
              saved.repository == repository else { return SavedFilters(repository: repository) }
        // Un orden que la pestaña no ofrece no se podría ver ni quitar en su menú.
        if !CandidateSortOrder.openOptions.contains(saved.mine.sortOrder) {
            saved.mine.sortOrder = CandidateFilter.mineDefault.sortOrder
        }
        if !CandidateSortOrder.openOptions.contains(saved.commented.sortOrder) {
            saved.commented.sortOrder = CandidateFilter.commentedDefault.sortOrder
        }
        if !CandidateSortOrder.candidateOptions.contains(saved.candidates.sortOrder) {
            saved.candidates.sortOrder = CandidateFilter().sortOrder
        }
        if !CandidateSortOrder.approvedOptions.contains(saved.approved.sortOrder) {
            saved.approved.sortOrder = CandidateFilter.approvedDefault.sortOrder
        }
        return saved
    }

    func save(to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: SettingsKey.savedFilters)
    }
}
