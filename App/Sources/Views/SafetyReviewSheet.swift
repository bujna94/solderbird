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
        #if os(macOS)
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(Theme.Spacing.large)
            Divider()
            ScrollView {
                checklist
                    .padding(Theme.Spacing.large)
            }
            Divider()
            footer
                .padding(Theme.Spacing.large)
        }
        .frame(width: 560)
        .frame(minHeight: 420, idealHeight: 640, maxHeight: 760)
        .onAppear { hazards = SafetyReview.hazards(in: editor.design) }
        #else
        // A sheet as wide as the screen: the heading scrolls with the list,
        // and the button that finishes stays in reach at the bottom.
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.large + Theme.Spacing.tight) {
                    header
                    checklist
                }
                .padding(.horizontal, Theme.Spacing.large)
                .padding(.bottom, Theme.Spacing.large)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { footer }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { editor.cancelSafetyReview() }
                }
            }
        }
        .onAppear { hazards = SafetyReview.hazards(in: editor.design) }
        #endif
    }

    private var checklist: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.large) {
            ForEach(hazards) { hazard in
                HazardSection(hazard: hazard, confirmed: $confirmed, key: { key(hazard, $0) })
            }
            Text("Solderbird is free software and comes with no warranty. You're responsible for the board you have made.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var header: some View {
        #if os(macOS)
        HStack(alignment: .top, spacing: Theme.Spacing.regular) {
            Image(systemName: "checkmark.shield")
                .font(.system(size: 30))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                Text("Review Before Manufacturing")
                    .font(.title2.weight(.semibold))
                Text(Self.introduction)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        #else
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            Image(systemName: "checkmark.shield")
                .font(.system(size: 34))
                .foregroundStyle(.tint)
                .padding(.bottom, Theme.Spacing.tight)
            Text("Review Before Manufacturing")
                .font(.title2.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
            Text(Self.introduction)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        #endif
    }

    private static let introduction = "AI designed parts of this board. The checks catch shorts and broken design rules, but not a wrong circuit. Confirm each point; the board house builds exactly what you send."

    private var progress: some View {
        Text("\(allChecks.count(where: confirmed.contains)) of \(allChecks.count) confirmed")
            .font(.callout)
            .foregroundStyle(.secondary)
            .monospacedDigit()
    }

    private var footer: some View {
        #if os(macOS)
        HStack {
            progress
            Spacer()
            Button("Cancel") { editor.cancelSafetyReview() }
                .keyboardShortcut(.cancelAction)
            Button(continueTitle) { editor.finishSafetyReview() }
                .keyboardShortcut(.defaultAction)
                .disabled(!done)
        }
        #else
        VStack(spacing: Theme.Spacing.small) {
            progress
            Button { editor.finishSafetyReview() } label: {
                Text(continueTitle)
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(!done)
        }
        .padding(.horizontal, Theme.Spacing.large)
        .padding(.vertical, Theme.Spacing.regular)
        .frame(maxWidth: .infinity)
        .background(.bar)
        #endif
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
        VStack(alignment: .leading, spacing: Self.rowSpacing) {
            title
            ForEach(hazard.missing, id: \.self) { missing in
                Label(missing, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, Self.indent)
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
                // For the tests of the phone's screens to find the points.
                .accessibilityIdentifier("review-point")
                .padding(.leading, Self.indent)
            }
        }
    }

    #if os(macOS)
    /// Under the title, past its icon.
    private static let indent: CGFloat = 28
    private static let rowSpacing = Theme.Spacing.small
    #else
    /// A phone has no width to spare for an indent, and rows a finger taps
    /// want more room between them.
    private static let indent: CGFloat = 0
    private static let rowSpacing = Theme.Spacing.regular + 2
    #endif

    private var title: some View {
        #if os(macOS)
        HStack(spacing: Theme.Spacing.small) {
            titleIcon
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
        #else
        // Where it was found goes under the title, where it has the width.
        // The icon takes the column the circles below it do.
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.regular) {
            titleIcon
            VStack(alignment: .leading, spacing: 2) {
                Text(hazard.title)
                    .font(.headline)
                if !hazard.found.isEmpty {
                    Text(hazard.found)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        #endif
    }

    private var titleIcon: some View {
        Image(systemName: icon)
            .foregroundStyle(hazard.kind == .general ? Color.secondary : Color.orange)
            .frame(width: Theme.checkColumn)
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
