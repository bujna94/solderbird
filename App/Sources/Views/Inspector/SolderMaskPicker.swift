import PCBCore
import SwiftUI

/// A row of swatches for the board's solder mask color, named as on
/// PCBWay's order page. The premium color (pink) comes last, set a little
/// apart with a star, and when it's chosen a line says what it means for
/// ordering.
struct SolderMaskPicker: View {
    let selection: SolderMask
    let choose: (SolderMask) -> Void

    private static let gold = Color(red: 0.91, green: 0.71, blue: 0.19)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                ForEach(SolderMask.allCases, id: \.self) { mask in
                    Button {
                        choose(mask)
                    } label: {
                        Circle()
                            .fill(Color(platform: Theme.Board.soldermask(mask)))
                            .overlay {
                                // Matte finishes get a faint ring, so they read apart from gloss.
                                Circle().strokeBorder(.primary.opacity(mask.isMatte ? 0.35 : 0.15), lineWidth: mask.isMatte ? 2 : 0.5)
                            }
                            .frame(width: 16, height: 16)
                            .padding(2)
                            .overlay {
                                if mask == selection {
                                    Circle().strokeBorder(Color.accentColor, lineWidth: 2)
                                }
                            }
                            .overlay(alignment: .topTrailing) {
                                if mask.isPCBWayAdvanced {
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 7, weight: .bold))
                                        .foregroundStyle(Self.gold)
                                        .offset(x: 3, y: -3)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, mask.isPCBWayAdvanced ? 4 : 0)
                    .help(mask.availability.map { "\(mask.title). \($0)" } ?? mask.title)
                    .accessibilityLabel(mask.isPCBWayAdvanced ? "\(mask.title), premium" : mask.title)
                    .accessibilityAddTraits(mask == selection ? .isSelected : [])
                }
            }
            if let note = selection.availability {
                Label {
                    Text(note)
                } icon: {
                    Image(systemName: "star.fill").foregroundStyle(Self.gold)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
