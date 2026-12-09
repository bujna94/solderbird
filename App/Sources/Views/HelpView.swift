import SwiftUI

/// A short built-in guide: the three steps and the shortcuts that matter.
struct HelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.large) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Designing a board").font(.largeTitle.weight(.semibold))
                    Text("Start from the board, not the schematic.").foregroundStyle(.secondary)
                }

                step(1, "Describe", "Write what the board should do, its size and what goes on it, then choose Create Board. Claude picks parts from the library, lays them out and asks a few questions. Recommended answers are already applied; pick another, or write your own under Something else, then choose Update Board.")
                step(2, "Arrange", "Drag parts where you want them, in 2D or 3D. Search the library on the left (tens of thousands of parts) and drag more in; rest the pointer on one to see it in 3D, and drag in the bubble to turn it. Choose Top or Bottom in the toolbar to work on that side. Lock (L) the parts that must not move. Parts that didn't fit wait beside the board: Auto Place (⌥⌘P) finds them room, using the back too, or Grow Board makes the board big enough.")
                step(3, "Start", "Claude adds the support circuitry each part needs, chooses pins to suit your layout and connects everything; then ground pours and routing follow. Afterwards every check runs on the result, and Claude fixes what they find. Everything Start does is one step you can undo; Claude says what it did in the conversation at the top of the sidebar, and resting on a part shows why it was added. Afterwards, ask Claude for changes in the field under the conversation, such as \"add a buzzer on GPIO 4\". Return sends; Shift-Return starts a new line. Or choose Talk (the microphone in the toolbar) and say it: speech recognition on this Mac turns it into text, sent as if you had typed it, and the answer is read out. Say \"undo\", \"stop\" or \"stop listening\" too.")

                VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                    Text("Shortcuts").font(.title2.weight(.semibold))
                    Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                        shortcut("R", "Rotate 90° (⇧R the other way)")
                        shortcut("F", "Flip to the other side of the board")
                        shortcut("L", "Lock or unlock")
                        shortcut("⌥⌘P", "Auto Place the selected parts, or the ones beside the board")
                        shortcut("⌫", "Delete (⌘Z brings it back)")
                        shortcut("Arrows", "Nudge by 0.5 mm (⇧ for 5 mm)")
                        shortcut("X", "Route tool: click a pad, click to bend, click a pad to finish")
                        shortcut("D", "Dimension tool, in 2D and 3D: click a part's edge or center, then a board edge, hole or another part, and type the distance. Click a value to change it; the board's width and height work the same way")
                        shortcut("T", "Text tool, in 2D and 3D: click on the board and type a note to print on the silkscreen. Select text to change it, its size or its side. A connector's menu labels its pins with their nets")
                        shortcut("V", "While routing: add a via and switch layer")
                        shortcut("/", "While routing: flip the corner")
                        shortcut("Esc", "Cancel routing or clear the selection")
                        shortcut("⌘A", "Select all parts (⇧⌘A from anywhere)")
                        shortcut("Corner drag", "Drag a corner of the board to resize it; parts and tracks stay where they are. Click the size shown afterwards to type an exact one")
                        shortcut("Rest on a part", "Shows what it is, and the pin and net under the pointer")
                        shortcut("⌥ drag", "Move without snapping to the grid")
                        shortcut("3D drag", "Drag a part to move it, drag elsewhere to orbit (over or under the board), ⇧ drag to pan")
                        shortcut("3D double-click", "Show the whole board")
                        shortcut("⌘1 ⌘2 ⌘3", "2D editor, 3D view, schematic")
                        shortcut("0  +  −", "Show the whole board, zoom in, zoom out (with ⌘ too)")
                        shortcut("⇧⌘D", "Describe the board, or once it has parts, tell Claude what to change")
                        shortcut("↩ / ⇧↩", "In the description or Ask Claude: send, or start a new line")
                        shortcut("⇧⌘↩", "Start")
                        shortcut("⌥⌘R", "Autoroute what isn't routed yet")
                        shortcut("⇧⌘I", "Import the board outline from a DXF")
                        shortcut("⇧⌘E", "Export manufacturing files")
                    }
                }

                VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                    Text("Ordering boards").font(.title2.weight(.semibold))
                    Text("Choose your manufacturer in the board inspector so the design is checked against what they can build. When the problems badge shows no problems and nothing is left unrouted, choose Order (File › Order from PCBWay…) and pick bare boards or assembled: the files go to PCBWay in one step and their order page opens with the board filled in, ready for you to check the quote. For assembled boards, turn on PCB Assembly there. For another manufacturer, choose File › Export Manufacturing Files and upload the gerbers.zip; the BOM and pick-and-place files are for assembly. When the boards arrive, the Bring-Up Check (Design › Bring-Up Check…) walks you through measuring one with a multimeter before you power it, showing on the board where each probe goes.")
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("AI features use your own Anthropic or OpenAI API key, and the model you choose, in Settings. Your design is only sent to that model's provider when you use Describe, Start, a change request or Talk (your voice stays on this Mac: only the words are sent).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(32)
            .frame(maxWidth: 640, alignment: .leading)
        }
        .frame(minWidth: 560, minHeight: 520)
    }

    private func step(_ number: Int, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.regular) {
            Text("\(number)")
                .font(.title3.weight(.bold))
                .frame(width: 34, height: 34)
                .background(Color.accentColor.opacity(0.15), in: .circle)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title3.weight(.semibold))
                Text(text).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func shortcut(_ keys: String, _ action: String) -> some View {
        GridRow {
            Text(keys).font(.body.monospaced().weight(.medium))
            Text(action).foregroundStyle(.secondary)
        }
    }
}
