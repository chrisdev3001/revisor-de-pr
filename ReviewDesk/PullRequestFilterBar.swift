import SwiftUI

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

/// Interruptor para poner arriba un tipo de PR, con cuántas hay.
private struct PriorityToggle: View {
    let icon: String
    let title: String
    let count: Int
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(.orange)

            Text(title)
                .font(.callout)

            Text("\(count)")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    isOn ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.08),
                    in: Capsule()
                )
                .foregroundStyle(isOn ? Color.accentColor : .secondary)

            Toggle(title, isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
        }
    }
}

struct PullRequestFilterBar: View {
    @Binding var filter: CandidateFilter
    let authors: [String]
    let milestones: [String]
    let resultCount: Int
    let defaultDraft: DraftFilter
    let defaultSort: CandidateSortOrder
    /// Solo «Comentadas»: cuántas PR hay de cada tipo que se puede poner arriba.
    var lostApprovalCount: Int?
    var myTurnCount: Int?
    /// Solo «Para revisar»: cuántas PR no aparecen y por qué.
    var hiddenSummary: String?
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
                .help("Cambiar el orden de la lista")
            }

            HStack(spacing: 10) {
                if let hiddenSummary {
                    Label(hiddenSummary, systemImage: "eye.slash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .help("PR abiertas que no aparecen en «Para revisar». No cuenta las tuyas ni las que están en Comentadas. Busca una por su título para saber su motivo.")
                }
                if let myTurnCount {
                    PriorityToggle(
                        icon: "arrow.triangle.2.circlepath",
                        title: "Te toca primero",
                        count: myTurnCount,
                        isOn: $filter.prioritizeMyTurn
                    )
                    .help("Muestra primero las PR con commits nuevos desde tu review")
                }
                if let lostApprovalCount {
                    PriorityToggle(
                        icon: "checkmark.circle.badge.xmark",
                        title: "Approve perdido primero",
                        count: lostApprovalCount,
                        isOn: $filter.prioritizeLostApproval
                    )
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
