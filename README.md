# Solderbird
<img src="Tools/icon/solderbird.png" alt="" width="96">

A native PCB design app for Mac (and soon iPhone and iPad) that works
**board first**. Describe the board
and what it should do, arrange the parts in 3D, press **Start**, and the app
works out the schematic, nets, pin assignments and routing, following PCB
design rules. Everything it generates stays editable.

> **Status:** early. Download the Mac app from
> [Releases](https://github.com/bujna94/solderbird/releases/latest), or read
> about it at [solderbird.com](https://solderbird.com). The code still says
> simplePCB (its old working title) in places users don't see.

![A 100 × 100 mm Raspberry Pi CM5 board with two stepper drivers, 4S charging and USB-C PD, designed and routed by Solderbird](docs/screenshots/board.png)

<p>
<img src="docs/screenshots/3d.png" alt="The same board in 3D" width="49%">
<img src="docs/screenshots/schematic.png" alt="The first sheet of its generated schematic" width="49%">
</p>

The board above came from one paragraph: *"Board 100×100 mm, 4 mounting holes
3 mm, 10 mm from the edges in the corners. In the middle a Raspberry Pi CM5.
2× TMC2208 modules connected to GPIO, connectors for 2 NEMA 17 motors. Power
from an external 4S 18650 pack… charged from a USB-C port… RGB LED."* Start
added 70-odd support parts, wired every pin, poured ground and routed it with
no design-rule violations.

## What it does

- **Describe:** write what the board should do. Claude plans the board size,
  layers, mounting holes and main parts, lays them out, and asks a few
  multiple-choice questions, each with a recommended answer.
- **Arrange:** drag parts in 2D or 3D, or place them exactly with Fusion-style
  dimensions (press D: click a part's edge, then a board edge, type the
  distance). The library has real KiCad footprints, symbols and 3D models,
  including Raspberry Pi CM5/CM4, StepStick modules, 4S charging and battery
  management parts.
- **Start:** Claude adds the support circuitry each part needs, chooses pins to
  suit your layout and wires everything. Electrical rule checks gate the result,
  then ground pours and routing follow. It's all one undoable step; Claude
  explains what it did in the conversation, and each part says why it was added.
- **Do it by hand too:** an interactive router with vias, an autorouter for
  what's left (Design › Autoroute), copper pours, live design rule checks
  against JLCPCB, PCBWay or OSH Park, and DXF outline import.
- **Order:** one click sends the board to PCBWay and opens the filled-in order
  page; or export Gerber X2, Excellon, BOM and pick-and-place files for any
  board house.

AI features use your own Anthropic or OpenAI API key (Settings), billed to
you by that provider. Your design is sent to the provider only when you use
the AI, and to PCBWay only when you order. See [SECURITY.md](SECURITY.md).

## Requirements

- macOS 26 or later
- Xcode 26 or later (Swift 6.2+)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`make bootstrap` installs it with Homebrew)

## Building

```sh
make bootstrap   # once: installs XcodeGen
make test        # runs the core test suite
make selftest    # builds the app and runs its offscreen UI self-test
make phonecheck  # opens the iPhone app's screens in the simulator; fails when one doesn't fit
make run         # generates the Xcode project, builds and launches the app
```

The Xcode project is generated from `project.yml` and isn't checked in. Run
`make project` after pulling changes that touch it, then open
`simplePCB.xcodeproj`.

## Parts library

The bundled library is generated from the KiCad libraries (CC-BY-SA 4.0 with
the KiCad design exception) by `Tools/libpipeline`. To rebuild it you need
OpenCascade (`brew install opencascade`):

```sh
make library
```

Add parts by editing `Tools/libpipeline/catalog.json`.

## Repository layout

| Path | Contents |
|---|---|
| `App/` | The app for Mac, iPad and iPhone: editor, inspectors, document handling (`App/Sources/Platform` holds what differs per platform) |
| `Packages/PCBKit/` | Swift package with the app's engine, one module per area: `PCBCore` (design model, geometry, edits, file format, pours), `PCBLibrary` (parts library, KiCad importers), `PCBImport` (DXF), `PCBRules` (DRC, ERC, fab profiles), `PCBExport` (Gerber, Excellon, BOM, CPL), `PCBAI` (Claude client, planner, circuit designer), `PCBRoute` (autorouter), `PCBSchematic` (schematic generation) |
| `Tools/` | `libpipeline` (builds the parts library), `stepconvert` (STEP → mesh), `icon` (draws the app icon), `release` (builds the DMG) |
| `Site/` | The solderbird.com landing page |
| `project.yml` | Xcode project definition, including the product name and identifiers |
| `PLAN.md` | Product plan, architecture and roadmap |

## Design file format

A design is saved as a `.spcb` package (a folder) containing pretty-printed
JSON with sorted keys, so designs diff cleanly in git:

- `manifest.json`: format version and the app version that wrote it
- `design.json`: the design. Lengths are millimeters, angles are degrees, and
  coordinates have their origin at the board's lower-left corner with Y up.

Internally all lengths are whole nanometers, so geometry is exact.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

Solderbird is free software, licensed under the
[GNU General Public License v3.0 or later](LICENSE).
