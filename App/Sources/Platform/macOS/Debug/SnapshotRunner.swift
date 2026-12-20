#if DEBUG
import AppKit
import PCBAI
import PCBCore
import PCBLibrary
import PCBRoute
import PCBRules
import SwiftUI
import simd

/// Renders editor scenarios to PNG files and quits, for checking the UI
/// without driving it with keystrokes:
///
///     simplePCB.app/Contents/MacOS/simplePCB --snapshot /path/to/folder
///
/// Windows are rendered offscreen, so this never takes focus. Metal content
/// (the 3D view) doesn't appear in offscreen renders.
@MainActor
enum SnapshotRunner {
    static var outputDirectory: URL? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--snapshot"), arguments.indices.contains(index + 1) else { return nil }
        return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    }

    struct Scenario {
        let name: String
        let size: CGSize
        let setUp: (EditorModel) -> Void
        /// Runs once the window is laid out, to drive the canvas with events.
        var interact: ((EditorModel, BoardCanvasView) -> Void)?
    }

    static let scenarios: [Scenario] = [
        Scenario(name: "empty-example", size: CGSize(width: 1400, height: 860)) { _ in },
        Scenario(name: "parts-placed", size: CGSize(width: 1400, height: 860)) { editor in
            placeSampleParts(in: editor)
            // A row on the back, to show the bottom's colors beside the top's.
            let back = editor.design.parts.dropFirst(4).prefix(4).map(\.id)
            editor.perform(.flipParts(Set(back)))
        },
        Scenario(name: "part-selected", size: CGSize(width: 1400, height: 860)) { editor in
            placeSampleParts(in: editor)
            if let first = editor.design.parts.first { editor.selection = [first.id] }
        },
        Scenario(name: "compact-window", size: CGSize(width: 980, height: 640)) { editor in
            placeSampleParts(in: editor)
        },
        Scenario(name: "dxf-import", size: CGSize(width: 1400, height: 860)) { editor in
            let url = FileManager.default.temporaryDirectory.appending(path: "snapshot-outline.dxf")
            try? sampleDXF.write(to: url, atomically: true, encoding: .utf8)
            editor.importBoardOutline(from: url)
            print("snapshot: dxf notice: \(editor.notice?.message ?? "none")")
        },
        Scenario(name: "describe", size: CGSize(width: 1400, height: 860)) { editor in
            editor.showsDescribePanel = true
        },
        Scenario(name: "describe-change", size: CGSize(width: 1400, height: 860)) { editor in
            editor.perform(cannedPlan.edit(library: editor.library, description: "CM5 motor controller"))
            editor.showsDescribePanel = true
        },
        Scenario(name: "planned-cm5-answered", size: CGSize(width: 1400, height: 860)) { editor in
            editor.perform(cannedPlan.edit(library: editor.library, description: "CM5 motor controller"))
            // A changed answer: Update under the questions, then the field.
            editor.perform(.choose("4", for: "layers"))
            editor.perform(.choose("onboard", for: "battery"))
            editor.showsDescribePanel = false
            editor.say(.user, "CM5 motor controller")
            editor.say(.claude, cannedPlan.summary, footnote: "Planned with Claude Opus 5.5 for about $0.21.")
            editor.say(.questions, "Questions")
            editor.say(.user, "Move the USB-C connector to the left edge.")
            editor.say(.claude, "Moved J3 to the left edge, centered vertically, and rerouted its two pairs.\n\nThe status LED is now closer to the USB port; move it if you'd rather keep it in the corner.", footnote: "Claude Opus 5.5 · $0.08")
        },
        Scenario(name: "planned-cm5", size: CGSize(width: 1400, height: 860)) { editor in
            editor.perform(cannedPlan.edit(library: editor.library, description: "CM5 motor controller"))
            // One question answered (it folds away), one still open.
            editor.perform(.choose("4", for: "layers"))
            editor.showsDescribePanel = false
            print("snapshot: planned parts=\(editor.design.parts.map(\.reference)) problems=\(editor.freshAnalysis.problems.map(\.message))")
            // Timing for a heavy analysis: CM5 pads plus two ground pours.
            var heavy = editor.design
            heavy.nets.append(Net(name: "GND", netClass: .ground, pins: heavy.parts.compactMap { part in
                heavy.footprint(of: part)?.pads.first.map { PinReference(part: part.id, pad: $0.number) }
            }))
            heavy.addGroundPours()
            let clock = ContinuousClock()
            let elapsed = clock.measure { _ = DesignAnalysis(design: heavy, revision: -1, knowledge: PartLibrary.builtIn.knowledge) }
            print("snapshot: heavy analysis took \(elapsed)")
        },
        Scenario(name: "example-esp32", size: CGSize(width: 1400, height: 860)) { editor in
            editor.document.design = Examples.document(Examples.esp32).design
            editor.showsDescribePanel = false
            editor.zoomToFit()
            print("snapshot: esp32 example parts=\(editor.design.parts.map(\.reference)) problems=\(editor.freshAnalysis.problems.map(\.message))")
        },
        Scenario(name: "schematic", size: CGSize(width: 1400, height: 860)) { editor in
            let lib = editor.library
            guard let ldo = lib.part(id: "ams1117-3.3"), let cap = lib.part(id: "c-0603"), let led = lib.part(id: "led-0603"),
                  let resistor = lib.part(id: "r-0603"), let header = lib.part(id: "header-1x02") else { return }
            for (part, x) in [(header, 20.0), (ldo, 60), (cap, 45), (cap, 75), (resistor, 100), (led, 120)] {
                editor.place(part, at: .mm(x, 50))
            }
            let ids = editor.design.parts.map(\.id)
            func pin(_ index: Int, _ pad: String) -> PinReference { PinReference(part: ids[index], pad: pad) }
            editor.document.design.nets = [
                Net(name: "VIN", netClass: .power, pins: [pin(0, "1"), pin(1, "3"), pin(2, "1")]),
                Net(name: "GND", netClass: .ground, pins: [pin(0, "2"), pin(1, "1"), pin(2, "2"), pin(3, "2"), pin(5, "1")]),
                Net(name: "+3V3", netClass: .power, pins: [pin(1, "2"), pin(3, "1"), pin(4, "1")]),
                Net(name: "LED_A", pins: [pin(4, "2"), pin(5, "2")]),
            ]
            editor.showsDescribePanel = false
            editor.viewMode = .schematic
            if let directory = outputDirectory {
                Task {
                    try? await editor.schematicPDF().write(to: directory.appending(path: "schematic-app.pdf"))
                }
            }
        },
        Scenario(name: "autoroute", size: CGSize(width: 1400, height: 860), setUp: { editor in
            let lib = editor.library
            editor.document.design = Design(board: .rectangular(width: .mm(60), height: .mm(40), cornerRadius: .mm(2)))
            guard let ldo = lib.part(id: "ams1117-3.3"), let cap = lib.part(id: "c-0603"), let led = lib.part(id: "led-0603"),
                  let resistor = lib.part(id: "r-0603"), let header = lib.part(id: "header-1x02") else { return }
            for (part, point) in [(header, Point.mm(8, 20)), (ldo, .mm(30, 22)), (cap, .mm(20, 12)), (cap, .mm(40, 12)), (resistor, .mm(48, 30)), (led, .mm(54, 20))] {
                editor.place(part, at: point)
            }
            let ids = editor.design.parts.map(\.id)
            func pin(_ index: Int, _ pad: String) -> PinReference { PinReference(part: ids[index], pad: pad) }
            editor.document.design.nets = [
                Net(name: "VIN", netClass: .power, pins: [pin(0, "1"), pin(1, "3"), pin(2, "1")]),
                Net(name: "GND", netClass: .ground, pins: [pin(0, "2"), pin(1, "1"), pin(2, "2"), pin(3, "2"), pin(5, "1")]),
                Net(name: "+3V3", netClass: .power, pins: [pin(1, "2"), pin(3, "1"), pin(4, "1")]),
                Net(name: "LED_A", pins: [pin(4, "2"), pin(5, "2")]),
            ]
            editor.clearSelection()
            editor.showsDescribePanel = false
        }, interact: { editor, _ in
            editor.autoroute()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let analysis = editor.freshAnalysis
                print("snapshot: autoroute tracks=\(editor.design.tracks.count) vias=\(editor.design.vias.count) unrouted=\(analysis.unroutedCount) problems=\(analysis.problems.map(\.message)) notice=\(editor.notice?.message ?? "none")")
            }
        }),
        Scenario(name: "start-report", size: CGSize(width: 1400, height: 860)) { editor in
            editor.perform(cannedPlan.edit(library: editor.library, description: "CM5 motor controller"))
            editor.showsDescribePanel = false
            // What Start leaves in the conversation.
            editor.say(.user, "Start: complete the circuit and route the board.")
            editor.say(.claude, "Added 5 V and 3.3 V regulation, decoupling for the CM5, 100 µF bulk capacitors at each driver's VMOT, and wired STEP/DIR/EN to GPIOs on the side facing the drivers.\n\n- **BMS:** the 4S BMS is a placeholder; pick a module before ordering.\n- **Drivers:** check the motor current setting on the TMC2208 trimmers.", footnote: "14 parts added · 31 nets · all routed\nClaude Opus 5.5 · $0.42 · undo with ⌘Z")
        },
        Scenario(name: "routing", size: CGSize(width: 1400, height: 860), setUp: { editor in
            guard let resistor = editor.library.part(id: "r-0805"), let led = editor.library.part(id: "led-0805") else { return }
            editor.place(resistor, at: .mm(80, 50))
            editor.place(led, at: .mm(110, 60))
            editor.place(resistor, at: .mm(80, 30))
            editor.clearSelection()
        }, interact: { editor, canvas in
            let pads = editor.design.padInstances()
            guard pads.count >= 6 else { return }
            editor.tool = .route
            canvas.tool = .route
            // R1 pad 2 → bend → D1 pad 1.
            click(canvas, at: pads[1].center)
            click(canvas, at: .mm(95, 50))
            click(canvas, at: pads[2].center)
            // R1 pad 1 → R2 pad 1 with a via in the middle.
            click(canvas, at: pads[0].center)
            click(canvas, at: .mm(72, 40))
            press(canvas, "v")
            click(canvas, at: .mm(76, 31))
            press(canvas, "v")
            click(canvas, at: pads[4].center)
            editor.tool = .select
            let net = editor.design.netsByPin[pads[0].pin]
            if let net {
                editor.perform(.renameNet(net, to: "GND"))
                editor.perform(.setNetClass(net, .ground))
                editor.perform(.addZone(Zone(net: net, layer: .bottom(of: editor.design.board.stackup), outline: editor.design.board.outline.contour)))
            }
            if let directory = outputDirectory {
                editor.exportManufacturingFiles(to: directory.appending(path: "routing-export"), reveal: false)
            }
            let design = editor.design
            print("snapshot: export notice: \(editor.notice?.message ?? "none")")
            print("snapshot: routing nets=\(design.nets.map(\.name)) tracks=\(design.tracks.count) vias=\(design.vias.count) unrouted=\(editor.freshAnalysis.unroutedCount) problems=\(editor.freshAnalysis.problems.map(\.message))")
        }),
        Scenario(name: "dimensions", size: CGSize(width: 1400, height: 860), setUp: { editor in
            guard let module = editor.library.part(id: "stepstick") else { return }
            editor.place(module, at: .mm(60, 45))
            editor.clearSelection()
        }, interact: { editor, canvas in
            guard let part = editor.design.parts.last, let bounds = editor.design.dimensionBounds(of: part.id) else { return }
            // Dimension tool: the module's left edge, then the board's left edge; type 15.
            editor.tool = .dimension
            canvas.tool = .dimension
            click(canvas, at: Point(x: bounds.min.x, y: bounds.center.y + .mm(3)))
            click(canvas, at: Point(x: editor.design.board.bounds.min.x, y: bounds.center.y + .mm(3)))
            canvas.dimensionField?.stringValue = "15"
            canvas.commitDimensionField()
            // And its bottom edge 12 mm above the board's bottom edge, set directly.
            editor.perform(.addDimension(PlacementDimension(axis: .y, part: part.id, anchor: .min, reference: .board(.min)), offset: .mm(12)))
            // The board's left edge, then its right edge: its width; type 180.
            let board = editor.design.board.bounds
            click(canvas, at: Point(x: board.min.x, y: board.center.y))
            click(canvas, at: Point(x: board.max.x, y: board.center.y))
            canvas.dimensionField?.stringValue = "180"
            canvas.commitDimensionField()
            let width = editor.design.board.bounds.width.millimeters
            print("snapshot: dimensions board width \(width) mm — \(abs(width - 180) < 0.001 ? "OK" : "WRONG")")
            editor.tool = .select
            canvas.tool = .select
            let after = editor.design.dimensionBounds(of: part.id)
            let left = after.map { ($0.min.x - editor.design.board.bounds.min.x).millimeters } ?? -1
            let bottom = after.map { ($0.min.y - editor.design.board.bounds.min.y).millimeters } ?? -1
            let ok = abs(left - 15) < 0.001 && abs(bottom - 12) < 0.001 && editor.design.dimensions.count == 2
            print("snapshot: dimensions left \(left) mm, bottom \(bottom) mm, \(editor.design.dimensions.count) dimensions, undo \(editor.undoManager?.undoMenuItemTitle ?? "-") — \(ok ? "OK" : "WRONG")")
        }),
    ]

    /// What a planning call returns for the CM5 example, without calling the API.
    static let cannedPlan = DesignPlan(
        summary: "A 200 × 100 mm carrier for a Raspberry Pi CM5 driving two stepper motors.",
        board: .init(width: .mm(200), height: .mm(100), cornerRadius: .mm(1), copperLayers: 4, holeCount: 4, holeDiameter: .mm(3.2), holeInset: .mm(10)),
        parts: [
            .init(libraryID: "rpi-cm5", label: "Raspberry Pi CM5", placement: .center),
            .init(libraryID: "stepstick", quantity: 2, label: "TMC2208 driver", placement: .left),
            .init(libraryID: "jst-xh-4", quantity: 2, label: "NEMA 17 connector", placement: .left, atEdge: true),
            .init(libraryID: "usb-c-16p", label: "USB-C charging", placement: .bottom, atEdge: true),
            .init(libraryID: "led-ws2812b", label: "RGB LED", placement: .topRight),
        ],
        missingParts: [
            .init(name: "4S BMS", purpose: "Cell protection and balancing", size: .mm(25, 20), height: .mm(3), placement: .right),
        ],
        decisions: [
            Decision(id: "layers", question: "How many copper layers?", options: [
                .init(id: "4", title: "4 layers", detail: "Dense CM5 connectors, solid ground and power planes."),
                .init(id: "2", title: "2 layers", detail: "Cheaper, but CM5 fan-out gets much harder."),
            ], recommended: "4"),
            Decision(id: "battery", question: "Where should the 4S battery go?", options: [
                .init(id: "external", title: "External pack via XT30", detail: "Keeps the board compact."),
                .init(id: "onboard", title: "4× 18650 holders on the board", detail: "Uses about 85 × 80 mm of the board."),
            ], recommended: "external"),
        ]
    )

    static func click(_ canvas: BoardCanvasView, at point: Point, count: Int = 1) {
        guard let window = canvas.window else { return }
        let location = canvas.convert(canvas.viewPoint(point), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1) else { continue }
            if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
        }
    }

    static func press(_ canvas: BoardCanvasView, _ characters: String) {
        guard let window = canvas.window, let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0) else { return }
        canvas.keyDown(with: event)
    }

    /// An L-shaped 120 × 80 mm board in inches-free millimeters: a rounded
    /// outer corner, a rectangular cutout and three M3 holes.
    static let sampleDXF: String = {
        var entities: [String] = []
        func line(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) {
            entities.append("0\nLINE\n8\nOutline\n10\n\(x1)\n20\n\(y1)\n11\n\(x2)\n21\n\(y2)")
        }
        func arc(_ cx: Double, _ cy: Double, _ r: Double, _ start: Double, _ end: Double) {
            entities.append("0\nARC\n8\nOutline\n10\n\(cx)\n20\n\(cy)\n40\n\(r)\n50\n\(start)\n51\n\(end)")
        }
        func circle(_ cx: Double, _ cy: Double, _ r: Double) {
            entities.append("0\nCIRCLE\n8\nOutline\n10\n\(cx)\n20\n\(cy)\n40\n\(r)")
        }
        // Outline drawn from an offset origin to exercise normalization.
        let ox = 500.0, oy = 300.0
        line(ox, oy, ox + 110, oy)
        arc(ox + 110, oy + 10, 10, 270, 360)
        line(ox + 120, oy + 10, ox + 120, oy + 40)
        line(ox + 120, oy + 40, ox + 60, oy + 40)
        line(ox + 60, oy + 40, ox + 60, oy + 80)
        line(ox + 60, oy + 80, ox, oy + 80)
        line(ox, oy + 80, ox, oy)
        // Cutout.
        line(ox + 20, oy + 20, ox + 40, oy + 20)
        line(ox + 40, oy + 20, ox + 40, oy + 30)
        line(ox + 40, oy + 30, ox + 20, oy + 30)
        line(ox + 20, oy + 30, ox + 20, oy + 20)
        circle(ox + 5, oy + 5, 1.6)
        circle(ox + 112, oy + 33, 1.6)
        circle(ox + 5, oy + 75, 1.6)
        return "0\nSECTION\n2\nHEADER\n9\n$INSUNITS\n70\n4\n0\nENDSEC\n0\nSECTION\n2\nENTITIES\n"
            + entities.joined(separator: "\n") + "\n0\nENDSEC\n0\nEOF\n"
    }()

    /// A spread of library parts across the CM5 example board, with one
    /// deliberate overlap so problem highlighting shows up.
    static func placeSampleParts(in editor: EditorModel) {
        // Small parts, so the grid stays readable now that the library has
        // many modules (whose names sort first, e.g. "1.8\" TFT…").
        let wanted = editor.library.parts.filter { $0.category != .modules }.prefix(12)
        for (index, part) in wanted.enumerated() {
            let column = Double(index % 4), row = Double(index / 4)
            editor.place(part, at: .mm(40 + column * 35, 25 + row * 25))
        }
        if let first = wanted.first {
            editor.place(first, at: .mm(41, 25.5))
        }
        editor.selection = []
    }

    /// Commands every release must have in the menu bar. Checked in snapshot
    /// mode, because offscreen renders don't show menus.
    static let requiredMenuItems = [
        "Settings…", "New from Example", "Import Board Outline from DXF…", "Export Manufacturing Files…",
        "Export Schematic PDF…", "Describe Board…", "Start", "Autoroute", "2D Editor", "3D View", "Schematic",
        "Zoom to Fit", "Rotate 90° Counter-Clockwise", "Solderbird Guide", "Acknowledgements", "About Solderbird",
    ]

    static func checkMenus() {
        var titles = Set<String>()
        func collect(_ menu: NSMenu?) {
            for item in menu?.items ?? [] {
                titles.insert(item.title)
                collect(item.submenu)
            }
        }
        collect(NSApp.mainMenu)
        let missing = requiredMenuItems.filter { !titles.contains($0) }
        print("snapshot: menus top level=\(NSApp.mainMenu?.items.map(\.title) ?? [])")
        print(missing.isEmpty ? "snapshot: menus OK" : "snapshot: MENU ITEMS MISSING: \(missing)")
    }

    /// Makes edits the way the UI does, with a window's undo manager, and
    /// checks the Undo menu item would name them.
    static func checkUndoNames() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        let editor = EditorModel(document: PCBDocument(design: .Examples.cm5MotorController))
        guard let undoManager = window.undoManager else {
            print("snapshot: UNDO CHECK FAILED: no undo manager")
            return
        }
        editor.undoManager = undoManager
        // Each edit in its own group, as separate user actions would be;
        // grouping by event could merge two scripted edits into one step.
        undoManager.groupsByEvent = false
        func perform(_ edit: DesignEdit) {
            undoManager.beginUndoGrouping()
            editor.perform(edit)
            undoManager.endUndoGrouping()
        }
        perform(.setOutline(.rectangle(width: .mm(150), height: .mm(100), cornerRadius: .mm(1))))
        DispatchQueue.main.async {
            let first = undoManager.undoMenuItemTitle
            perform(.placeCornerHoles(inset: .mm(5), diameter: .mm(3.2)))
            DispatchQueue.main.async {
                let second = undoManager.undoMenuItemTitle
                undoManager.undo()
                let afterUndo = undoManager.undoMenuItemTitle
                let ok = first == "Undo Change Board Shape" && second == "Undo Place Corner Holes" && afterUndo == "Undo Change Board Shape"
                print("snapshot: undo titles \(first) / \(second) / after undo: \(afterUndo) — \(ok ? "OK" : "WRONG")")
                // UndoManager doesn't retain its targets; keep the document alive.
                withExtendedLifetime((window, editor)) {}
            }
        }
    }

    /// Renders a saved design the way a user would see it: the board in the
    /// editor, in 3D from two angles, and the schematic.
    static func renderDesign(at url: URL, to directory: URL) {
        guard let data = try? Data(contentsOf: url), var design = try? JSONDecoder().decode(Design.self, from: data) else {
            print("snapshot: can't read \(url.path)")
            exit(1)
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // An unrouted design gets what Start adds after the circuit: ground
        // pours and routing.
        if design.tracks.isEmpty {
            design.addGroundPours()
            let semaphore = DispatchSemaphore(value: 0)
            let input = design
            nonisolated(unsafe) var routed = input
            Task.detached {
                let result = await Autorouter().route(input)
                try? result.edit.apply(to: &routed)
                print("snapshot: routed, \(result.unrouted.count) unrouted")
                semaphore.signal()
            }
            semaphore.wait()
            design = routed
            try? JSONEncoder().encode(design).write(to: directory.appending(path: "routed.json"))
        }
        var windows: [(String, NSWindow)] = []
        for (name, mode) in [("board", EditorModel.ViewMode.board2D), ("board-3d", .board3D), ("schematic", .schematic)] {
            let editor = EditorModel(document: PCBDocument(design: design))
            editor.viewMode = mode
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1600, height: 1000), styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .aqua)
            window.contentView = NSHostingView(rootView: SnapshotContent(editor: editor))
            window.setFrameOrigin(CGPoint(x: -10_000, y: -10_000))
            windows.append((name, window))
        }
        let renders = Task {
            let library = EditorModel(document: PCBDocument(design: design)).library
            for (name, orbit, elevation) in [("3d-front", 0.0, Float(0.85)), ("3d-angle", 0.7, Float(0.6)), ("3d-top", 0.0, Float(1.5))] {
                try? await render3D(design, library: library, orbit: orbit, elevation: elevation, markers: false, to: directory.appending(path: "\(name).png"))
            }
            // As the 3D view shows a new board, at the size of its pane in a
            // 1600 × 1000 window at 2×; for pictures of the whole window.
            if let size = ProcessInfo.processInfo.arguments.firstIndex(of: "--pane").flatMap({ index -> CGSize? in
                let values = ProcessInfo.processInfo.arguments.dropFirst(index + 1).prefix(2).compactMap(Double.init)
                return values.count == 2 ? CGSize(width: values[0], height: values[1]) : nil
            }) {
                try? await render3D(design, library: library, orbit: 0, side: true, size: size, markers: false, to: directory.appending(path: "3d-side.png"))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
            for (name, window) in windows {
                guard let view = window.contentView, let representation = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: representation)
                try? representation.representation(using: .png, properties: [:])?.write(to: directory.appending(path: "\(name).png"))
                print("snapshot: \(name)")
            }
            // Big boards take a while in 3D; finish those first.
            Task {
                await renders.value
                exit(0)
            }
        }
    }

    /// Checks the live 3D view in an offscreen window: RealityKit must draw
    /// with the view's own camera, and a mouse drag on a part must move it.
    static func checkLive3D() {
        let editor = EditorModel(document: PCBDocument(design: .Examples.cm5MotorController))
        placeSampleParts(in: editor)
        editor.clearSelection()
        let size = CGSize(width: 1200, height: 800)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: Board3DView(editor: editor).frame(width: size.width, height: size.height))
        // RealityKit only draws, and SwiftUI only routes events, for a window on
        // screen. Keep it all but invisible and let real clicks pass through;
        // the test's own events go straight to the window.
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()

        var camera: OrbitCamera?
        var cameraReported = false
        Board3DView.probe = { project, current, viewSize in
            guard let current else { return }
            // The drag aims with the camera as it is last, after any refit.
            camera = current
            guard !cameraReported else { return }
            // Before the first frame RealityKit projects everything to the origin.
            guard let first = editor.design.parts.first,
                  let probe = project(OrbitCamera.world(first.placement.position)), probe != .zero
            else { return }
            let thickness = editor.design.board.stackup.thickness.millimeters
            var worst: CGFloat = 0
            for part in editor.design.parts {
                let world = OrbitCamera.world(part.placement.position, height: thickness)
                guard let ours = current.project(world, in: viewSize), let theirs = project(world) else { continue }
                worst = max(worst, hypot(ours.x - theirs.x, ours.y - theirs.y))

            }
            cameraReported = true
            camera = current
            print("snapshot: live 3D camera differs from RealityKit by \(String(format: "%.2f", worst)) pt — \(worst < 1 ? "OK" : "WRONG")")
        }

        // The smallest part, so nothing else sits in front of it.
        func area(of part: Part) -> Double {
            let bounds = editor.design.footprint(of: part)?.outline.bounds
            return (bounds?.width.millimeters ?? .infinity) * (bounds?.height.millimeters ?? .infinity)
        }
        // Selection changes make the view update, by which time it has drawn.
        for (delay, selection) in [(2.5, editor.design.parts.prefix(1).map(\.id)), (3.0, [])] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { editor.selection = Set(selection) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            Board3DView.probe = nil
            if !cameraReported { print("snapshot: live 3D camera — WRONG (RealityKit never projected)") }
            guard let camera, let view = window.contentView,
                  let part = editor.design.parts.min(by: { area(of: $0) < area(of: $1) })
            else {
                print("snapshot: live 3D drag — WRONG (view never reported its camera)")
                return
            }
            let thickness = editor.design.board.stackup.thickness.millimeters
            let start = part.placement.position, goal = start + .mm(20, 0)
            let before = Dictionary(uniqueKeysWithValues: editor.design.parts.map { ($0.id, $0.placement.position) })
            guard let from = camera.project(OrbitCamera.world(start, height: thickness), in: size),
                  let to = camera.project(OrbitCamera.world(goal, height: thickness), in: size)
            else { return }
            func send(_ type: NSEvent.EventType, _ local: CGPoint, after delay: Double) {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    let flipped = view.isFlipped ? local : CGPoint(x: local.x, y: view.bounds.height - local.y)
                    let location = view.convert(flipped, to: nil)
                    guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
                    // Straight to the pointer layer: an inactive app's window can't
                    // become key, so the window would treat a click as activation.
                    guard let target = window.contentView?.hitTest(location) as? PointerInputView else {
                        print("snapshot: live 3D drag — WRONG (the pointer layer isn't on top)")
                        return
                    }
                    switch type {
                    case .leftMouseDown: target.mouseDown(with: event)
                    case .leftMouseDragged: target.mouseDragged(with: event)
                    default: target.mouseUp(with: event)
                    }
                }
            }
            send(.leftMouseDown, from, after: 0)
            for step in 1...10 {
                let t = CGFloat(step) / 10
                send(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t), after: 0.05 * Double(step))
            }
            send(.leftMouseUp, to, after: 0.6)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                let offset = (editor.design.part(part.id)?.placement.position ?? start) - start
                let othersMoved = editor.design.parts.filter { $0.id != part.id && before[$0.id] != $0.placement.position }.count
                let ok = abs(offset.x.millimeters - 20) < 0.6 && abs(offset.y.millimeters) < 0.6 && othersMoved == 0
                print("snapshot: live 3D drag moved \(part.reference) by (\(String(format: "%.2f", offset.x.millimeters)), \(String(format: "%.2f", offset.y.millimeters))) mm, \(othersMoved) others moved, selection \(editor.selection == [part.id] ? "is the part" : "wrong") — \(ok ? "OK" : "WRONG")")
                withExtendedLifetime(window) {}
            }
        }
    }

    /// Every inspector fits its card: a Form with something too wide in it
    /// grows past the card and scrolls sideways.
    static func checkInspectorWidths() {
        let editor = EditorModel(document: PCBDocument(design: .Examples.cm5MotorController))
        placeSampleParts(in: editor)
        let width = EditorView.inspectorWidth
        var inspectors: [(String, AnyView)] = [
            ("board", AnyView(BoardInspector(editor: editor))),
            ("empty board", AnyView(BoardInspector(editor: EditorModel(document: PCBDocument())))),
            ("parts", AnyView(MultiPartInspector(editor: editor))),
            ("copper", AnyView(CopperInspector(editor: editor))),
        ]
        inspectors += editor.design.parts.map { ("part \($0.reference)", AnyView(PartInspector(editor: editor, part: $0))) }
        var wide: [String] = []
        for (name, view) in inspectors {
            let host = NSHostingView(rootView: view.frame(width: width, height: 700))
            host.frame = CGRect(x: 0, y: 0, width: width, height: 700)
            host.layoutSubtreeIfNeeded()
            var stack: [NSView] = [host]
            while let view = stack.popLast() {
                if let scroll = view as? NSScrollView, scroll.hasVerticalScroller, scroll.frame.width > width + 1 {
                    wide.append("\(name) \(Int(scroll.frame.width))")
                }
                stack.append(contentsOf: view.subviews)
            }
        }
        print("snapshot: inspector widths \(wide.isEmpty ? "fit \(inspectors.count) inspectors — OK" : "too wide: \(wide.joined(separator: ", ")) — WRONG")")
    }

    /// A fitted 3D view, from above or underneath, centers the board in the
    /// space the floating cards leave clear.
    static func check3DFit() {
        let design = Design.Examples.cm5MotorController
        let size = CGSize(width: 1400, height: 900)
        let insets = EdgeInsets(top: 52, leading: 300, bottom: 0, trailing: 330)
        let clearCenter = CGPoint(x: (insets.leading + size.width - insets.trailing) / 2, y: (insets.top + size.height - insets.bottom) / 2)
        let center = OrbitCamera.world(design.board.bounds.center, height: design.board.stackup.thickness.millimeters)
        var misses: [String] = []
        for underneath in [false, true] {
            let camera = Board3DView.fittingCamera(for: design, in: size, insets: insets, underneath: underneath)
            guard let shown = camera.project(center, in: size) else {
                misses.append("\(underneath ? "bottom" : "top") behind camera")
                continue
            }
            let miss = hypot(shown.x - clearCenter.x, shown.y - clearCenter.y)
            if miss > 3 { misses.append("\(underneath ? "bottom" : "top") off by \(Int(miss)) pt (\(Int(shown.x - clearCenter.x)), \(Int(shown.y - clearCenter.y)))") }
        }
        print("snapshot: 3D fit \(misses.isEmpty ? "centered from top and bottom — OK" : misses.joined(separator: ", ") + " — WRONG")")
        checkOrbitTumbles()
    }

    /// Dragging up or down tumbles the camera round and round: over several
    /// turns its view stays square and never flips from one step to the next,
    /// and the board's center stays in the middle of the view.
    static func checkOrbitTumbles() {
        let size = CGSize(width: 1000, height: 700)
        let start = OrbitCamera(target: .zero, azimuth: 0.4, elevation: 0.85, distance: 0.2)
        var camera = start
        var previous = camera.basis
        var problems: [String] = []
        for step in 1...800 {
            camera.orbit(by: CGSize(width: 0, height: CGFloat(step) * 3), from: start)
            let basis = camera.basis
            let square = abs(simd_dot(basis.up, basis.forward)) < 1e-4 && abs(simd_dot(basis.right, basis.forward)) < 1e-4 && abs(simd_length(basis.up) - 1) < 1e-4
            if !square { problems.append("not square at step \(step)") }
            if simd_dot(basis.up, previous.up) < 0.9 || simd_dot(basis.right, previous.right) < 0.9 { problems.append("flipped at step \(step)") }
            if let center = camera.project(.zero, in: size), hypot(center.x - size.width / 2, center.y - size.height / 2) > 0.5 { problems.append("off center at step \(step)") }
            previous = basis
            if problems.count > 2 { break }
        }
        let turns = (camera.elevation - start.elevation) / (2 * .pi)
        print("snapshot: 3D orbit tumbles \(String(format: "%.1f", turns)) turns \(problems.isEmpty ? "smoothly — OK" : problems.joined(separator: ", ") + " — WRONG")")
    }

    /// Auto Place on a full board says so where it was asked; Grow Board
    /// shows the sizes it tries, then makes everything fit.
    static func checkPlacementFeedback() {
        let editor = EditorModel(document: PCBDocument(design: Design(board: .rectangular(width: .mm(20), height: .mm(15)))))
        let parts = editor.library.parts.filter { $0.category != .modules && $0.footprint.outline.bounds.width > .mm(4) }.prefix(6)
        for (index, part) in parts.enumerated() {
            editor.place(part, at: .mm(40 + Double(index) * 15, 40))
        }
        let waiting = editor.partsOffBoard.count
        var sizes: Set<String> = []
        editor.autoPlace(editor.partsOffBoard)
        let placing = editor.placementWork == .placing
        func poll(_ done: @escaping () -> Void) {
            if case .growing(let width, let height) = editor.placementWork { sizes.insert("\(width)x\(height)") }
            if editor.placementWork == nil { done() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { poll(done) } }
        }
        poll {
            let result = editor.placementResult ?? editor.notice?.message ?? "nothing"
            let saidInBanner = editor.placementResult != nil
            editor.growBoardToFit()
            poll {
                let ok = waiting > 0 && placing && saidInBanner && !sizes.isEmpty && editor.partsOffBoard.isEmpty
                print("snapshot: placement feedback \(waiting) waiting, auto place said \"\(result)\", grow tried \(sizes.count) sizes, then \(editor.notice?.message ?? "nothing") — \(ok ? "OK" : "WRONG")")
            }
        }
    }

    /// Clicking or resting on a part says what it is and what it's for, not
    /// just its package.
    static func checkPartDescriptions() {
        let library = PartLibrary.builtIn
        var design = Design(board: .rectangular(width: .mm(40), height: .mm(30)))
        var lines: [String] = []
        var ok = true
        for (index, query) in ["mcp73831", "USBLC6-2SC6", "ESP32-S3-MINI-1"].enumerated() {
            guard let source = library.part(id: query) ?? library.search(query, limit: 1).first else {
                lines.append("\(query): not in the library")
                ok = false
                continue
            }
            try? DesignEdit.place(source, at: Placement(position: .mm(8 + Double(index) * 12, 15))).apply(to: &design)
            guard var part = design.parts.last else { continue }
            // As Claude adds it: the part number and a reason.
            part.mpn = source.mpn ?? query
            part.reason = index == 1 ? "ESD protection on the USB data lines" : nil
            design.parts[design.parts.count - 1] = part
            let description = PartDescription(part, in: design, library: library)
            let footprintSummary = design.footprint(of: part).map { DisplayText.summary($0.summary) }
            if description.what == nil || description.what == footprintSummary { ok = false }
            lines.append("\(description.title): \(description.what ?? "—")\(description.why.map { " [\($0)]" } ?? "") (\(description.package ?? "module"))")
        }
        // As on a board Claude planned: the MA730 encoder with no part
        // number or value of its own still says what it is.
        if let encoder = library.search("MA730", limit: 1).first {
            try? DesignEdit.place(encoder, at: Placement(position: .mm(30, 25))).apply(to: &design)
            if var part = design.parts.last {
                part.mpn = nil
                part.value = nil
                design.parts[design.parts.count - 1] = part
                let description = PartDescription(part, in: design, library: library)
                if !description.title.contains("MA730") || description.datasheet == nil { ok = false }
                lines.append("\(description.title): \(description.what ?? "—") (datasheet \(description.datasheet?.host ?? "none"))")
            }
        } else {
            ok = false
        }
        print("snapshot: part descriptions \(lines.joined(separator: " | ")) — \(ok ? "OK" : "WRONG")")
    }

    /// The double-check after Claude's work finds nothing on a clean board
    /// and names the problems on one with parts on top of each other.
    static func checkDoubleCheckFindings() {
        let library = PartLibrary.builtIn
        guard let resistor = library.part(id: "r-0805") else { return }
        var design = Design(board: .rectangular(width: .mm(30), height: .mm(20)))
        try? DesignEdit.place(resistor, at: Placement(position: .mm(10, 10))).apply(to: &design)
        let clean = DesignReview.findings(in: design)
        try? DesignEdit.place(resistor, at: Placement(position: .mm(10.2, 10))).apply(to: &design)
        let overlapping = DesignReview.findings(in: design)
        let request = DesignReview.request(for: overlapping)
        let ok = clean.isEmpty && overlapping.contains { $0.contains("overlap") } && request.contains("overlap")
        print("snapshot: double-check finds \(clean.count) on a clean board, \(overlapping.count) with an overlap (\(overlapping.first ?? "nothing")) — \(ok ? "OK" : "WRONG")")
    }

    /// A library part dropped on the 2D board lands under the pointer (SwiftUI
    /// gives drop points from the top left; the canvas isn't flipped).
    static func checkLibraryDrop() {
        let editor = EditorModel(document: PCBDocument(design: Design(board: .rectangular(width: .mm(40), height: .mm(30)))))
        let canvas = BoardCanvasView(frame: CGRect(x: 0, y: 0, width: 480, height: 360))
        canvas.editor = editor
        canvas.design = editor.design
        canvas.zoomToFit()
        editor.canvas = canvas
        guard let part = editor.library.part(id: "r-0805"),
              let dragged = canvas.libraryPart(fromDrag: BoardCanvasView.libraryDragPrefix + part.id) else {
            print("snapshot: library drop couldn't read the dragged part — WRONG")
            return
        }
        let target = Point.mm(10, 8)
        let onScreen = canvas.viewPoint(target)
        canvas.drop(dragged, at: CGPoint(x: onScreen.x, y: canvas.bounds.height - onScreen.y))
        let placed = editor.design.parts.first?.placement.position
        let ok = placed.map { $0.distance(to: target) < .mm(0.6) } ?? false
        print("snapshot: library drop on 2D placed \(placed.map { "at \($0)" } ?? "nothing") for \(target) — \(ok ? "OK" : "WRONG")")
    }

    /// Dragging the board's lower-left corner out grows the board that way,
    /// keeps the part on it still on screen, and holes go with their corner.
    static func checkCornerResize(into directory: URL) {
        var design = Design(board: .rectangular(width: .mm(40), height: .mm(30), cornerRadius: .mm(2)))
        design.board.holes = [MountingHole(position: .mm(4, 4), diameter: .mm(3.2)), MountingHole(position: .mm(36, 26), diameter: .mm(3.2))]
        let editor = EditorModel(document: PCBDocument(design: design))
        if let part = editor.library.parts.first(where: { $0.category != .modules && $0.footprint.outline.bounds.width > .mm(4) }) {
            editor.place(part, at: .mm(20, 15))
        }
        let canvas = BoardCanvasView(frame: CGRect(x: 0, y: 0, width: 480, height: 360))
        canvas.editor = editor
        canvas.design = editor.design
        canvas.zoomToFit()
        let partOnScreen = editor.design.parts.first.map { canvas.viewPoint($0.placement.position) }
        let original = editor.design
        func partStill(in design: Design) -> Bool {
            guard let partOnScreen, let part = design.parts.first else { return false }
            let now = canvas.viewPoint(part.placement.position)
            return hypot(now.x - partOnScreen.x, now.y - partOnScreen.y) < 0.5
        }
        func mouse(_ type: NSEvent.EventType, at point: Point) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: canvas.viewPoint(point), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        // Taken on the outline, in the middle of the rounded corner.
        let grab = canvas.grabPoint(of: .bottomLeft)
        canvas.mouseDown(with: mouse(.leftMouseDown, at: grab))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, at: grab + .mm(-3, -2)))
        if let representation = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) {
            canvas.cacheDisplay(in: canvas.bounds, to: representation)
            try? representation.representation(using: .png, properties: [:])?.write(to: directory.appending(path: "corner-resize.png"))
        }
        canvas.mouseDragged(with: mouse(.leftMouseDragged, at: grab + .mm(-10, -5)))
        canvas.mouseUp(with: mouse(.leftMouseUp, at: grab + .mm(-10, -5)))
        let board = editor.design.board.bounds
        let still = partStill(in: editor.design)
        let holes = editor.design.board.holes.map(\.position) == [.mm(4, 4), .mm(46, 31)]
        // Undo puts the old design back; the part still mustn't jump.
        canvas.design = original
        let stillAfterUndo = partStill(in: original)
        // A bare board has nothing on it to keep still by; its far corner
        // still mustn't move.
        let bare = EditorModel(document: PCBDocument(design: Design(board: .rectangular(width: .mm(40), height: .mm(30)))))
        canvas.editor = bare
        canvas.design = bare.design
        canvas.zoomToFit()
        let farCorner = canvas.viewPoint(Point(x: .mm(40), y: .mm(30)))
        canvas.mouseDown(with: mouse(.leftMouseDown, at: .zero))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, at: .mm(-6, -4)))
        canvas.mouseUp(with: mouse(.leftMouseUp, at: .mm(-6, -4)))
        let farNow = canvas.viewPoint(Point(x: bare.design.board.bounds.width, y: bare.design.board.bounds.height))
        let bareStill = bare.design.board.bounds.width == .mm(46) && hypot(farNow.x - farCorner.x, farNow.y - farCorner.y) < 0.5
        // The new size stays up a moment; clicking it starts typing one.
        let lingers = canvas.boardSizeLinger != nil
        canvas.zoomToFit()
        if let representation = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) {
            canvas.cacheDisplay(in: canvas.bounds, to: representation)
            try? representation.representation(using: .png, properties: [:])?.write(to: directory.appending(path: "corner-resize-linger.png"))
        }
        var typing = false
        if let label = canvas.boardSizeLabels[.x] {
            canvas.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: label.midX, y: label.midY), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            typing = canvas.dimensionField?.stringValue == "46"
            canvas.cancelDimension()
        }
        let ok = board.width == .mm(50) && board.height == .mm(35) && still && holes && stillAfterUndo && bareStill && lingers && typing
        print("snapshot: corner resize \(DimensionPicking.format(board.width.millimeters)) × \(DimensionPicking.format(board.height.millimeters)) mm, part \(still ? "still" : "moved"), holes \(holes ? "with their corners" : "wrong"), undo \(stillAfterUndo ? "still" : "jumps"), bare board \(bareStill ? "still" : "jumps"), size \(lingers ? "stays up" : "gone") and \(typing ? "takes a typed value" : "can't be clicked") — \(ok ? "OK" : "WRONG")")
    }

    /// Resting the pointer on a part shows what it is; moving off takes it
    /// away.
    static func checkHoverBubble(into directory: URL) {
        var design = Design(board: .rectangular(width: .mm(40), height: .mm(30)))
        design.board.holes = []
        let editor = EditorModel(document: PCBDocument(design: design))
        guard let library = editor.library.parts.first(where: { $0.category != .modules && $0.footprint.outline.bounds.width > .mm(4) }) else {
            print("snapshot: hover bubble — WRONG (no part to place)")
            return
        }
        editor.place(library, at: .mm(20, 15))
        let canvas = BoardCanvasView(frame: CGRect(x: 0, y: 0, width: 480, height: 360))
        canvas.editor = editor
        canvas.design = editor.design
        canvas.zoomToFit()
        func move(to point: CGPoint) {
            canvas.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!)
        }
        let part = editor.design.parts[0]
        move(to: canvas.viewPoint(part.placement.position))
        let early = canvas.hoverBubble.isShowing
        // Waits for the bubble; a busy main thread can make its timer late.
        func whenShown(tries: Int = 20, _ then: @escaping () -> Void) {
            if canvas.hoverBubble.isShowing || tries == 0 { return then() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { whenShown(tries: tries - 1, then) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + HoverBubble.delay) { whenShown {
            let shown = canvas.hoverBubble.isShowing
            let title = canvas.hoverBubble.content?.title ?? ""
            if let representation = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) {
                canvas.cacheDisplay(in: canvas.bounds, to: representation)
                try? representation.representation(using: .png, properties: [:])?.write(to: directory.appending(path: "hover-bubble.png"))
            }
            move(to: CGPoint(x: 5, y: 5))
            let gone = !canvas.hoverBubble.isShowing
            let ok = !early && shown && title.hasPrefix(part.reference) && gone
            print("snapshot: hover bubble \(early ? "too soon" : "waits"), then \(shown ? "shows \"\(title)\"" : "never shows"), \(gone ? "goes" : "stays") off the part — \(ok ? "OK" : "WRONG")")
        } }
    }

    /// Return sends a description or a request; Shift-Return starts a new
    /// line instead, in a text editor and in a growing text field alike.
    static func checkReturnToSubmit() {
        @MainActor final class Box { var text = "", sent = 0 }
        struct Field: View {
            let box: Box
            let editor: Bool
            @State var text = ""
            var body: some View {
                Group {
                    if editor {
                        TextEditor(text: $text).returnToSubmit { box.sent += 1 }
                    } else {
                        TextField("", text: $text, axis: .vertical).returnToSubmit { box.sent += 1 }
                    }
                }
                .onChange(of: text) { _, text in box.text = text }
            }
        }
        // Acts as the focused window without taking the keyboard from
        // whatever the user is typing in.
        final class KeyWindow: NSWindow { override var isKeyWindow: Bool { isVisible } }
        var results: [String] = []
        func test(editor: Bool, then next: @escaping () -> Void) {
            let box = Box()
            let window = KeyWindow(contentRect: CGRect(x: -10_000, y: -10_000, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Field(box: box, editor: editor).frame(width: 400, height: 300))
            window.orderFrontRegardless()
            func textView(in view: NSView) -> NSView? {
                view is NSTextView || view is NSTextField ? view : view.subviews.lazy.compactMap(textView).first
            }
            func press(_ flags: NSEvent.ModifierFlags) {
                guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) else { return }
                window.sendEvent(event)
            }
            // Keys go in once the text is ready to take them; a cold first
            // launch can take longer than a warm one to get there.
            func whenEditing(tries: Int = 40, _ then: @escaping () -> Void) {
                if window.firstResponder is NSTextView || tries == 0 { return then() }
                if let view = textView(in: window.contentView!) { window.makeFirstResponder(view) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { whenEditing(tries: tries - 1, then) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { whenEditing {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { press(.shift) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { press([]) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    let ok = box.text == "\n" && box.sent == 1
                    results.append("\(editor ? "editor" : "field") \(box.text.debugDescription) sent \(box.sent)\(ok ? "" : " WRONG")")
                    window.close()
                    next()
                }
            } }
        }
        test(editor: true) {
            test(editor: false) {
                let ok = !results.joined().contains("WRONG")
                print("snapshot: return to submit \(results.joined(separator: ", ")) — \(ok ? "OK" : "FAILED")")
                exit(0)
            }
        }
    }

    static func renderWindows(to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var windows: [(String, NSWindow)] = []
        let views: [(String, NSAppearance.Name, EditorModel.ViewMode)] = [
            ("window-light", .aqua, .board2D), ("window-dark", .darkAqua, .board2D), ("window-3d", .darkAqua, .board3D),
        ]
        for (name, appearance, mode) in views {
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.appearance = NSAppearance(named: appearance)
            let host = NSHostingView(rootView: ContentView(document: PCBDocument(design: .Examples.cm5MotorController), viewMode: mode))
            host.sceneBridgingOptions = [.toolbars, .title]
            window.contentView = host
            window.title = "CM5 Motor Controller"
            window.setFrameOrigin(CGPoint(x: -10_000, y: -10_000))
            windows.append((name, window))
        }
        // The safety review before manufacturing, for a board with a battery
        // and motors, as the AI would leave it.
        // The same once the assistant's review has answered the points: the
        // ones it verified fold away, and what it left says what to look at.
        for (name, appearance, checked) in [("safety-review-light", NSAppearance.Name.aqua, false), ("safety-review-dark", .darkAqua, false), ("safety-review-offer", .aqua, false), ("safety-review-checked-light", .aqua, true), ("safety-review-checked-dark", .darkAqua, true)] {
            var design = Design.Examples.cm5MotorController
            design.intent.aiChanged = true
            if checked {
                design.intent.pointChecks = SafetyReview.points(in: design).map { point in
                    if point.check.personal {
                        return PointCheck(point: point.key, verdict: .yours, note: point.check.text.contains("polarity") ? "BT1's + pad is the one nearer the board edge: your pack's red lead goes there." : "")
                    }
                    if point.check.text.hasPrefix("Connectors") {
                        return PointCheck(point: point.key, verdict: .yours, note: "J3 is wired 1 = A+, 2 = A−, 3 = B+, 4 = B−. Check it against your motor's lead order.")
                    }
                    if point.check.text.hasPrefix("The driver's current limit") {
                        return PointCheck(point: point.key, verdict: .problem, note: "R7 (0.11 Ω) sets 1.8 A a coil, more than a 1.2 A motor takes. Ask for 0.22 Ω, or tell me your motor's rating.")
                    }
                    return PointCheck(point: point.key, verdict: .verified, note: "F1, a 2 A fuse, sits 3 mm from BT1's + pad; U3 (DW01A) cuts the cell off at 2.4 V and 4.3 V.")
                }
            }
            let editor = EditorModel(document: PCBDocument(design: design))
            editor.pendingRelease = .order
            let host = NSHostingView(rootView: SafetyReviewSheet(editor: editor, assistantAvailable: name.hasSuffix("offer")))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            window.setFrameOrigin(CGPoint(x: -10_000, y: -10_000))
            windows.append((name, window))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            for (name, window) in windows {
                guard let frame = window.contentView?.superview, let representation = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { continue }
                frame.cacheDisplay(in: frame.bounds, to: representation)
                let url = directory.appending(path: "\(name).png")
                try? representation.representation(using: .png, properties: [:])?.write(to: url)
                print("snapshot: \(url.path)")
                // Scroll views whose content is wider than they are scroll sideways.
                var stack: [NSView] = [frame]
                while let view = stack.popLast() {
                    if let scroll = view as? NSScrollView, scroll.hasVerticalScroller, let document = scroll.documentView,
                       document.frame.width > scroll.contentSize.width + 1 {
                        print("snapshot: \(name) scroll view \(Int(scroll.frame.minX))…\(Int(scroll.frame.maxX)) is \(Int(scroll.contentSize.width)) wide, its content \(Int(document.frame.width)) — WRONG")
                    }
                    stack.append(contentsOf: view.subviews)
                }
            }
            exit(0)
        }
    }

    static func run(in directory: URL) {
        // `--design file.json` renders that one design: board, 3D and schematic.
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--design"), arguments.indices.contains(index + 1) {
            renderDesign(at: URL(fileURLWithPath: arguments[index + 1]), to: directory)
            return
        }
        // `--window` draws whole document windows, title bar and toolbar
        // included, as they appear on screen.
        if arguments.contains("--window") {
            renderWindows(to: directory)
            return
        }
        // Typing needs the keyboard, which the many snapshot windows would take.
        if arguments.contains("--keys") {
            checkReturnToSubmit()
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { exit(0) }
            return
        }
        // The live 3D check needs a quiet main thread, so it runs on its own.
        if ProcessInfo.processInfo.arguments.contains("--live-3d") {
            checkLive3D()
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { exit(0) }
            return
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        PartThumbnail.isEnabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { checkMenus() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { checkUndoNames() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { checkInspectorWidths() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { check3DFit() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { checkPlacementFeedback() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.7) { checkCornerResize(into: directory) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { checkHoverBubble(into: directory) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.9) { checkLibraryDrop() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.95) { checkDoubleCheckFindings() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { checkPartDescriptions() }
        var windows: [(name: String, window: NSWindow)] = []
        let appearances: [(String, NSAppearance.Name)] = [("dark", .darkAqua), ("light", .aqua)]
        for scenario in scenarios {
            for (suffix, appearance) in appearances {
                let editor = EditorModel(document: PCBDocument(design: .Examples.cm5MotorController))
                scenario.setUp(editor)
                let window = NSWindow(
                    contentRect: CGRect(origin: .zero, size: scenario.size),
                    styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                    backing: .buffered,
                    defer: false
                )
                window.appearance = NSAppearance(named: appearance)
                window.contentView = NSHostingView(rootView: SnapshotContent(editor: editor))
                window.setFrameOrigin(CGPoint(x: -10_000, y: -10_000))
                windows.append(("\(scenario.name)-\(suffix)", window))
                if let interact = scenario.interact {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        guard let canvas = editor.canvas else { return }
                        interact(editor, canvas)
                    }
                }
            }
        }

        Task {
            // The library bubble turns its part when dragged: another angle
            // renders another picture.
            let library = PartLibrary.builtIn
            if let part = library.part(id: "usb-c-16p") {
                let renderer = PartPreviewRenderer.shared
                let front = await renderer.image(for: part, library: library)
                let turned = await renderer.image(for: part, library: library, azimuth: PartPreviewRenderer.azimuth + 1.5, elevation: 0.3)
                let differs = front.flatMap { $0.dataProvider?.data as Data? } != turned.flatMap { $0.dataProvider?.data as Data? }
                if let turned {
                    let representation = NSBitmapImageRep(cgImage: turned)
                    try? representation.representation(using: .png, properties: [:])?.write(to: directory.appending(path: "bubble-turned.png"))
                }
                print("snapshot: bubble turns its part \(front != nil && turned != nil && differs ? "— OK" : "— WRONG")")
            }
            for (name, angle) in [("3d-perspective", 0.0), ("3d-side", 1.0)] {
                let editor = EditorModel(document: PCBDocument(design: .Examples.cm5MotorController))
                placeSampleParts(in: editor)
                do {
                    try await render3D(editor.design, library: editor.library, orbit: angle, to: directory.appending(path: "\(name).png"))
                } catch {
                    print("snapshot: 3D render failed: \(error)")
                }
            }
        }

        // The auxiliary windows.
        let auxiliary: [(String, AnyView, CGSize)] = [
            ("settings", AnyView(SettingsView()), CGSize(width: 560, height: 420)),
            ("guide", AnyView(HelpView()), CGSize(width: 680, height: 900)),
            ("acknowledgements", AnyView(AcknowledgementsView()), CGSize(width: 640, height: 640)),
        ] + [("usb-a", "usb-a"), ("ap63203", "ap63203"), ("rpi-cm5", "rpi-cm5"), ("lm358", "LM358 SOIC"), ("stm32", "STM32F103C8"), ("jst", "JST PH 4"), ("tact12", "tactile switch 12x12"), ("esp32-mini-1u", "esp32-s3-mini-1u"), ("esp32-mini-1", "esp32-s3-mini-1"), ("esp32-c6-mini-1", "RF_Module:ESP32-C6-MINI-1")].compactMap { name, query in
            // The 3D bubble the library shows on hover, for curated parts and
            // ones from the full KiCad library.
            let library = PartLibrary.builtIn
            let part = library.part(id: query) ?? library.search(query, limit: 1).first
            return part.map { ("bubble-\(name)", AnyView(PartPreviewBubble(part: $0, library: library)), CGSize(width: 290, height: 330)) }
        }
        for (name, view, size) in auxiliary {
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .aqua)
            window.contentView = NSHostingView(rootView: view)
            window.setFrameOrigin(CGPoint(x: -10_000, y: -10_000))
            windows.append((name, window))
        }

        // Give SwiftUI a few run-loop turns to lay out and draw.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            for (name, window) in windows {
                guard let view = window.contentView, let representation = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: representation)
                let url = directory.appending(path: "\(name).png")
                try? representation.representation(using: .png, properties: [:])?.write(to: url)
                print("snapshot: \(url.path)")
            }
            exit(0)
        }
    }
}

/// The editor without the document window chrome.
private struct SnapshotContent: View {
    let editor: EditorModel

    var body: some View {
        EditorView(editor: editor, showsLibrary: .constant(true), showsInspector: .constant(true), sheetTab: .constant(.settings))
    }
}
#endif
