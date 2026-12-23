import AppKit
import SwiftUI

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

struct PullRequestTableHeader: View {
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

struct PullRequestRow: View {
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
                    if item.isMyTurn {
                        Label("Commits nuevos desde tu review", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    if showsApprovers { reviewStatus }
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

    /// En «Mis PR»: quién pidió cambios, a quién se espera y si está lista.
    private var reviewStatus: some View {
        HStack(spacing: 10) {
            if item.isReadyToMerge {
                Label("Lista para mergear", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .help("Tiene approve, el CI está verde y GitHub permite mergearla")
            } else {
                Label("Aún no está lista", systemImage: "circle.dashed")
                    .foregroundStyle(.secondary)
                    .help("Falta para mergearla:\n" + item.mergeBlockers.map { "• \($0)" }.joined(separator: "\n"))
            }
            if !item.changesRequestedBy.isEmpty {
                Label("Cambios pedidos por \(mentions(item.changesRequestedBy))", systemImage: "arrow.uturn.backward.circle")
                    .foregroundStyle(.orange)
                    .help(mentions(item.changesRequestedBy))
            }
            if !item.awaitedReviewers.isEmpty {
                Label("Esperando a \(mentions(item.awaitedReviewers))", systemImage: "hourglass")
                    .foregroundStyle(.secondary)
                    .help(mentions(item.awaitedReviewers))
            }
        }
        .font(.caption)
        .lineLimit(1)
    }

    private func mentions(_ logins: [String]) -> String {
        logins.map { "@\($0)" }.joined(separator: ", ")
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
