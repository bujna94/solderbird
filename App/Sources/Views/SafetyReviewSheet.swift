import PCBRules
import SwiftUI

/// Before an AI-designed board is exported or ordered: what to confirm,
/// from the hazards found on the board, one checkbox each.
struct SafetyReviewSheet: View {
    let editor: EditorModel
    @State private var hazards: [SafetyReview.Hazard] = []
    @State private var confirmed: Set<String> = []

    private var allChecks: [String] { hazards.flatMap { hazard in hazard.checks.map { key(hazard, $0) } } }
    private var done: Bool { !allChecks.isEmpty && allChecks.allSatisfy(confirmed.contains) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(Theme.Spacing.large)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.large) {
                    ForEach(hazards) { hazard in
                        HazardSection(hazard: hazard, confirmed: $confirmed, key: { key(hazard, $0) })
                    }
                    Text("Solderbird is free software and comes with no warranty. You're responsible for the board you have made.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(Theme.Spacing.large)
            }
            Divider()
            footer
                .padding(Theme.Spacing.large)
        }
        .frame(width: 560)
        .frame(minHeight: 420, idealHeight: 640, maxHeight: 760)
        .onAppear { hazards = SafetyReview.hazards(in: editor.design) }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.regular) {
            Image(systemName: "checkmark.shield")
                .font(.system(size: 30))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                Text("Review Before Manufacturing")
                    .font(.title2.weight(.semibold))
                Text("AI designed parts of this board. The checks catch shorts and broken design rules, but not a wrong circuit. Confirm each point; the board house builds exactly what you send.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footer: some View {
        HStack {
            Text("\(allChecks.count(where: confirmed.contains)) of \(allChecks.count) confirmed")
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
            Button("Cancel") { editor.cancelSafetyReview() }
                .keyboardShortcut(.cancelAction)
            Button(continueTitle) { editor.finishSafetyReview() }
                .keyboardShortcut(.defaultAction)
                .disabled(!done)
        }
    }

    private var continueTitle: String {
        switch editor.pendingRelease {
        case .export?: "Mark as Reviewed and Export"
        case .order?: "Mark as Reviewed and Order"
        case nil: "Mark as Reviewed"
        }
    }

    private func key(_ hazard: SafetyReview.Hazard, _ check: String) -> String {
        "\(hazard.kind.rawValue):\(check)"
    }
}

private struct HazardSection: View {
    let hazard: SafetyReview.Hazard
    @Binding var confirmed: Set<String>
    let key: (String) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            HStack(spacing: Theme.Spacing.small) {
                Image(systemName: icon)
                    .foregroundStyle(hazard.kind == .general ? Color.secondary : Color.orange)
                    .frame(width: 20)
                Text(hazard.title)
                    .font(.headline)
                if !hazard.found.isEmpty {
                    Text(hazard.found)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            ForEach(hazard.missing, id: \.self) { missing in
                Label(missing, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 28)
            }
            ForEach(hazard.checks, id: \.self) { check in
                Toggle(isOn: Binding(
                    get: { confirmed.contains(key(check)) },
                    set: { on in
                        if on { confirmed.insert(key(check)) } else { confirmed.remove(key(check)) }
                    }
                )) {
                    Text(check)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .checkboxToggleStyle()
                .padding(.leading, 28)
            }
        }
    }

    private var icon: String {
        switch hazard.kind {
        case .mains: "powerplug.fill"
        case .lithium: "battery.100percent.bolt"
        case .highVoltage: "bolt.fill"
        case .motor: "gearshape.2.fill"
        case .general: "checklist"
        }
    }
}
