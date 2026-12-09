import SwiftUI

/// "Mounting hole · Remove", over the holes picked on the board, so taking
/// one away is a tap on it and a tap here (or Delete).
struct HolePill: View, Equatable {
    /// Room around the pill for its shadow.
    static let margin: CGFloat = 8

    let count: Int
    let remove: () -> Void

    nonisolated static func == (lhs: HolePill, rhs: HolePill) -> Bool {
        lhs.count == rhs.count
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.small) {
            Image(systemName: "circle.circle")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(count == 1 ? "Mounting hole" : "\(count) mounting holes")
                .font(.callout.weight(.semibold))
                .fixedSize()
            Button(role: .destructive, action: remove) {
                Label(count == 1 ? "Remove" : "Remove \(count)", systemImage: "trash")
                    .fixedSize()
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(.red)
            #if os(macOS)
            .controlSize(.small)
            #endif
            .help(count == 1 ? "Take this hole out of the board" : "Take these holes out of the board")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        .padding(HolePill.margin)
    }
}
