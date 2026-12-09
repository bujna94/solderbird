# simplePCB — Plan

A native macOS PCB design app that works **board first**. You describe the board and what it should do. The app shows the parts in 3D on the board, you move them where you want, and you press **Start**. The app then works out everything else: support circuitry, the schematic, nets, pin assignments, routing, vias and pours. It follows PCB design rules and best practices. When it needs a decision from you, it asks a multiple-choice question and marks the option it recommends. Everything it generates can be edited by hand.

Competitors: KiCad, Altium, EAGLE (Autodesk retired EAGLE in June 2026, which leaves its users looking for a replacement), EasyEDA, Fusion Electronics.

---

## 1. Product idea

### Traditional flow (KiCad / Altium / EAGLE)
```
schematic → assign footprints → netlist → place → route → DRC → gerbers
```

### simplePCB flow
```
 Describe ──► Questions ──► 3D board with parts ──► you arrange ──► START ──► review & edit ──► export
 (text, DXF)  (options +    (auto-arranged          (drag, rotate,  (AI + algorithms   (diff, locks,
              recommended)   sensible first pass)    flip, lock)     do the rest)       re-run)
```

### What makes it different
1. **Placement drives the circuit.** The app picks GPIO/UART/SPI/I²C pins, connector pin order and driver orientation to suit where *you* put the parts. Schematic-first tools can't do this, because pins are assigned before anything is placed.
2. **The app asks instead of guessing.** Each ambiguity becomes a *Decision Card*: one question, 2–4 options, one marked as recommended, with a one-line reason. Answers are saved, so a re-run never asks the same thing again.
3. **Single source of truth.** One design model, with two editable views (board and schematic) that stay in sync.
4. **AI proposes, rules decide.** The AI handles intent, part choice and support circuitry. Deterministic code handles the electrical rule check (ERC), the design rule check (DRC), current and voltage checks, and the geometry. Nothing that fails these checks is shown as "done".
5. **Native Mac.** Metal 2D canvas, RealityKit 3D, trackpad gestures, real documents, instant launch.

---

## 2. Main user flow

### Step 1: Describe
One text box, plus an optional DXF drop:
> "Board 200×100 mm, 4 mounting holes 3 mm, 10 mm from the edges in the corners. In the middle a Raspberry Pi CM5. 2× TMC2208 modules connected to GPIO, connectors for 2 NEMA 17 motors, battery management for 4S 18650, RGB LED, USB-C charging port."

The app parses this into two editable structures:
- **Board spec:** outline, corner radius, holes (position, diameter, plated or not), layer count, fab profile. It is shown in an inspector, and every field can be changed.
- **Part list:** each phrase resolves to a concrete library part or module, for example "TMC2208 module" → StepStick-format TMC2208 on 2×8 female headers.

### Step 2: Decision Cards (before placement)
The app asks only what changes which parts go on the board. The worked example (§6) shows the real questions.

### Step 3: 3D board appears
- The board outline and mounting holes appear, along with every requested part in 3D, in a **sensible first arrangement**: the CM5 in the center as asked, connectors on edges, motor drivers next to their motor connectors, USB-C on an edge, battery parts grouped.
- Support parts the user didn't name (caps, resistors, protection) are **not shown yet**. They appear after Start, so the board stays uncluttered while you arrange the main parts.

### Step 4: You arrange
- Drag in 3D or 2D. Rotate (R), flip to the bottom side (F), lock (L).
- Connectors snap to edges. Live 3D collision check (module height, heatsink, overhang). Keepouts appear for holes and screw heads.
- A live ratsnest preview shows the *likely* connections between the main parts.

### Step 5: START
The full pipeline runs (§5). A progress panel shows each stage. A Decision Card can appear mid-run when a real choice comes up, for example "USB data lines: route to CM5 or charge-only?"

### Step 6: Review & edit
- Result: added support parts placed in 3D, a routed board, a generated schematic, and a DRC/ERC report.
- A change list ("+41 parts, +63 nets, GPIO12→STEP_X …"). Each item has a reason that cites the rule or datasheet behind it.
- Edit anything: move parts, reroute, edit the schematic, change an answer to a card, or use chat ("add a limit-switch connector for each axis"). Re-runs keep locked items.

### Step 7: Export
Gerber X2, Excellon, BOM, pick-and-place (JLC format), STEP assembly, PDF schematic, KiCad project.

---

## 3. Decision Cards

```
┌ Battery charging from USB-C ────────────────────────────────────────┐
│ 4S needs 16.8 V charge voltage — higher than USB-C's 5 V default.   │
│                                                                     │
│ ● USB-PD 20 V + buck-boost charger IC   (Recommended)               │
│   Works with any PD charger, up to ~60 W charging, I²C to CM5.      │
│ ○ USB-PD 20 V + simple buck charger                                 │
│   Fewer parts; needs a 20 V PD source, no 5 V-only chargers.        │
│ ○ No USB charging — external DC jack 24 V                           │
│                                                                     │
│                                       [Why?]  [Skip: use recommended] │
└─────────────────────────────────────────────────────────────────────┘
```
- Every card has a **recommended** option, so "Accept all recommended" gets you to a result in one click.
- **Why?** expands the reasoning, including a datasheet or best-practice reference.
- Cards are stored in `design.intent.decisions`. You can revisit and change them later, and the pipeline re-runs only the stages the change affects.
- Rules for asking: ask only when the options lead to different hardware, cost or safety. Never ask about things the rules already decide, such as trace width or decoupling.

---

## 4. UX & visual design

The UI must be **beautiful and easy to use**. This is a release requirement, not polish for later.

### Principles
1. **The board is the hero.** The canvas fills the window. Toolbars float over it with the macOS 26 Liquid Glass look. Inspectors slide in only when needed.
2. **Three steps, one obvious action each:**
   - **Describe**: a text box
   - **Arrange**: drag parts in 3D
   - **Start**: one large button
   A first-time user should never wonder what to do next.
3. **Progressive disclosure.** Beginners see parts, the board and Start. Layer stackups, net classes, rules and manual routing are always there, but kept out of the way until someone needs them.
4. **Direct manipulation with live feedback:**
   - drag in 3D with snapping guides (edges, centers, alignment to other parts)
   - instant collision highlights
   - a live ratsnest showing the expected connections
5. **No modal interruptions.**
   - Decision Cards appear inline beside the board, not as alerts.
   - Invalid input is flagged next to the field.
   - Everything can be undone, so nothing needs an "Are you sure?".
6. **Show the AI's work.**
   - Pressing Start animates the result: support parts settle into place and traces grow from pin to pin.
   - Every added item can be clicked to see *why* it's there.
7. **Physically beautiful rendering:**
   - realistic 3D: solder mask sheen, copper, silkscreen, accurate component models, soft shadows
   - a crisp 2D view at 120 Hz on ProMotion displays
8. **Mac-native and keyboard-friendly:**
   - standard menus, shortcuts, trackpad pinch and rotate, multiple windows, Quick Look previews of `.spcb` files
   - a ⌘K command palette for power users
9. **Accessible:**
   - light and dark mode
   - layer colors that color-blind users can tell apart
   - Reduce Motion respected
   - VoiceOver for inspectors and lists
   - high-contrast mode

### Process
- **Design first.** Every UI phase starts with mockups or an interactive prototype that the owner approves before it's built.
- **One design system:** spacing, typography, colors, layer palette, icons (SF Symbols plus custom PCB glyphs) and motion, defined once in code and reused everywhere.
- **Usability tests** with 5 people at each milestone. Target: someone new to the app gets from launch to a routed golden board in **under 5 minutes**.
- The Phase 0 inspector and preview are test harnesses and get replaced in Phase 1.

---

## 5. The pipeline behind START

The LLM handles intent, part selection, support circuitry and reading datasheets. Classical algorithms handle placement, pin choice, routing and checks.

```
  Board spec + placed parts + decisions
        │
  [1] Spec (LLM) ─ power tree, rails & currents, interfaces, constraints → JSON
        │
  [2] Circuit completion (LLM + Component Knowledge + Rule Packs)
        │   adds support parts (protection, regulation, decoupling, pull-ups, level shifting …)
        │   emits netlist ONLY through tool calls: add_part, connect(pin, net), set_netclass …
        │   may raise Decision Cards
        │
  [3] Validation (deterministic) ─ ERC, pin types, voltage domains, current budget,
        │   missing required externals → errors fed back to [2] (bounded repair loop)
        │
  [4] Pin assignment (algorithm) ─ swappable groups (GPIO, UART, PWM …) assigned to minimize
        │   ratsnest length + crossings given the user's placement
        │
  [5] Support-part placement (algorithm) ─ decoupling ≤ 2 mm from pin, bulk caps at driver
        │   VM pins, TVS next to connectors, switching regulator loop minimized; respects locks
        │
  [6] Stackup & net classes (rules) ─ layer count, widths from current (IPC-2152),
        │   clearances from voltage, impedance for USB pairs
        │
  [7] Routing (algorithm) ─ power/high-current first (pours), critical next (switcher loops,
        │   USB diff pair), then signals; vias; GND pour + stitching
        │
  [8] DRC + DFM vs fab profile → result + change list
```

### Component Knowledge (the core asset)
For each part or module, a verified record holds:
- pins: type, voltage domain, **alternate functions** (pin mux), current limits
- required externals as rules ("VM: ≥ 47 µF bulk within 10 mm", "GPIO_VREF must be tied to 3.3 V or 1.8 V")
- reference circuits, absolute max ratings, thermal notes, mechanical (height, keepouts)
- **modules** (CM5, StepStick drivers, ESP32 modules, BMS boards) are first-class parts: the footprint is the socket or connector, and the 3D model is the module mounted on it

It is built offline: datasheet → Claude extraction → schema validation → human spot-check. The starting set is about 200 curated popular parts and modules. Users can add parts by dropping in a datasheet, with a review screen.

### Rule Packs (best practices as code)
These are versioned, testable rules, not prompts:
- **Power:** reverse-polarity protection, input fuse, TVS on external connectors, bulk + ceramic decoupling, switching regulator layout (tight hot loop, solid GND under it)
- **Battery (Li-ion):** cell protection (OV/UV/OC/short), balancing, fuse in the pack path, temperature sensing (NTC) for charging, and copper sized for the full pack current
- **Motor drivers:** bulk cap at VM, wide motor phase traces, thermal copper under drivers, and logic kept away from phase traces
- **Digital:** pull-ups on I²C, level-shifting when the logic thresholds don't match, series resistors on long data lines
- **USB:** 90 Ω differential pair, CC resistors/PD controller, ESD at connector
- **Mechanical / DFM:** hole keepouts, edge clearance, fab-profile minimums, silkscreen legibility

Each added part and each routing rule cites the rule that produced it.

---

## 6. Worked example: CM5 dual-stepper battery board

**Input:** the description from §2.

### Board spec it builds
- Outline 200 × 100 mm, 1 mm corner radius (editable)
- 4 holes at (10, 10), (190, 10), (10, 90), (190, 90), with 6.5 mm keepout for the screw head

### Decision Cards it asks (recommended first)
| # | Question | Options |
|---|---|---|
| 1 | Mounting holes "3 mm" | **3.2 mm NPTH for M3 screws** · 3.0 mm exact · plated with GND ring |
| 2 | CM5 variant | **With eMMC** · Lite (adds microSD slot) |
| 3 | Layer count | **4-layer** (dense CM5 connectors, solid GND/power planes, high current) · 2-layer (cheaper, harder fanout) |
| 4 | Battery placement | **External 4S pack via XT30 connector** · 4× 18650 holders on the board (uses ~85 × 80 mm of the board) |
| 5 | 4S charging from USB-C | **USB-PD 20 V + buck-boost charger** · PD + buck charger · no USB charging |
| 6 | Cell protection / balancing | **On-board 4S protection + passive balancing** · external BMS board · none (not recommended) |
| 7 | USB-C data | **Charging + USB 2.0 to CM5** (needed to flash eMMC) · charging only |
| 8 | TMC2208 configuration | **STEP/DIR/EN + UART per driver** · STEP/DIR/EN only (configured with MS1/MS2 jumpers) |
| 9 | Motor connectors | **JST-XH 4-pin** · screw terminals · 2×2 pin headers |
| 10 | RGB LED | **Addressable WS2812B-type + 3.3→5 V level shifter (1 GPIO)** · plain RGB LED on 3 PWM GPIOs |

### What START adds automatically (no questions, decided by the rules)
- **Power tree:** XT30 → fuse → reverse-polarity MOSFET → battery bus (12–16.8 V)
  - → TMC2208 VM ×2, each with ≥ 100 µF bulk + 100 nF next to the module
  - → 5 V / 5 A buck converter → CM5 (CM5 needs 5 V at up to 5 A)
  - CM5's own 3.3 V output → TMC2208 VIO, LED level shifter, pull-ups
- **USB-C:** PD sink controller requesting 20 V, CC handling, ESD diodes, data pair to the CM5 USB 2.0 port, and an nRPIBOOT button for eMMC flashing
- **Battery:** 4S protection + balance resistors, NTC connector for charge temperature, and the charger's I²C telemetry wired to the CM5 for pack voltage and current. This matters because **the CM5 has no ADC**, so battery voltage has to come from the charger's I²C telemetry.
- **CM5 rules:** GPIO_VREF tied to 3.3 V; power/activity LED; PWR_BUT routed to a button; 2× DF40 board-to-board connectors at the exact spacing the CM5 requires
- **Pin assignment:**
  - STEP/DIR/EN ×2 and UART ×2 go on the GPIOs nearest the side where you placed the drivers
  - the LED data line goes on a GPIO near the LED
  - I²C goes to the charger
- **Routing:**
  - battery bus and motor phases as wide traces or pours, sized for current
  - the buck converter's hot loop kept tight with GND underneath
  - the USB pair at 90 Ω differential
  - inner layers: solid GND plane and a power plane
- **3D checks:** driver modules are tall, so no parts under them and room for heatsinks; the CM5 heatsink keepout; holes clear of copper

### What you then see
A 3D board with every part placed and routed, a readable 6-block schematic (Power input, Battery, 5 V regulator, CM5, Motor drivers, UI/LED), and a list of what was added and why. You can drag a driver to another spot and press **Re-route**. Pins are re-optimized and the routing updates.

---

## 7. Architecture

### Tech stack
| Area | Choice | Why |
|---|---|---|
| Language | Swift 6.4 (strict concurrency), C++ interop where useful | native, fast, one toolchain |
| App shell | SwiftUI + AppKit (`NSDocument`-based) | menus, multi-window, undo, autosave, versions |
| 2D editor canvas | Metal (`MTKView`) custom renderer | 10k+ primitives at 120 Hz |
| 3D view | RealityKit (`RealityView`) | modern Apple 3D, PBR, USDZ native, drag gestures |
| Polygon geometry | Clipper2 (Boost license, C++) | pours, clearances, DRC |
| STEP import/export | OpenCascade (LGPL), isolated in a helper tool | only realistic STEP kernel |
| DXF import | own parser (LINE, ARC, CIRCLE, LWPOLYLINE, SPLINE, units) | small and avoids GPL libdxfrw |
| AI | provider-agnostic `LLMProvider` layer; **bring your own key** (Keychain), called directly from the app; default Claude Opus 5.5 (Fable 5.1 and Sonnet 5.5 selectable) / Haiku 5.5, OpenAI as second provider | no servers, user controls cost and data, swappable after benchmarking |
| Distribution | open source on GitHub (**GPL-3.0**); Developer ID signed + notarized DMG on GitHub Releases, Sparkle auto-update, Homebrew cask | no App Store sandbox limits on helper processes, fast updates |
| Units | `Int64` nanometers internally | exact, with no float drift |
| File format | `.spcb` package: a folder with JSON files plus cached meshes | git-friendly, diffable |

### Module layout
One Swift package (`Packages/PCBKit`) with one module per area, so modules
share a single dependency graph and test run.
```
simplePCB/
├─ project.yml             XcodeGen project definition; holds the product name and identifiers
├─ App/                    SwiftUI/AppKit app target, windows, inspectors, Decision Card UI
├─ Packages/PCBKit/Sources/
│  ├─ PCBCore/             design model, edits + undo, units, geometry, file format   ✅ Phase 0
│  ├─ PCBLibrary/          parts & modules, KiCad importers, Component Knowledge, search
│  ├─ PCBImport/           DXF outline, text→board-spec, (later) KiCad/EAGLE import
│  ├─ PCBRender2D/         Metal renderer, hit-testing, layers, ratsnest
│  ├─ PCBRender3D/         RealityKit scene, board mesh, 3D drag, collision checks
│  ├─ PCBRules/            DRC, ERC, Rule Packs, fab profiles, IPC-2152 width calc
│  ├─ PCBAI/               Claude client, prompts, tool schema, spec/completion pipeline,
│  │                       Decision Card generation, proposal diff
│  ├─ PCBOptimize/         initial arrangement, support-part placement, pin assignment
│  ├─ PCBRoute/            autorouter (2–4 layers), interactive router, pours
│  ├─ PCBSchematic/        auto schematic layout, symbols, schematic editing
│  └─ PCBExport/           Gerber X2, Excellon, BOM, CPL, PDF, STEP (via helper), KiCad
├─ Evals/                  reference designs + graders for AI pipeline (model/prompt regression gate)
└─ Tools/
   ├─ libpipeline/         KiCad libs → library DB; WRL/STEP → USDZ; datasheet → knowledge
   └─ stephelper/          OpenCascade STEP ↔ mesh (separate process)
```

### Core data model (simplified)
```
Design
 ├─ board: outline, holes, stackup, fabProfile, rules
 ├─ parts[]: id, refdes, libraryRef, MPN, value, position, rotation, side,
 │           locked, origin (user | ai), reason (rule/datasheet citation)
 ├─ nets[]: id, name, class (power / high-current / diffpair / signal), pins[]
 ├─ copper: tracks[], vias[], zones[]   (locked / origin flags)
 ├─ schematic: sheets[] → symbols, wires, labels (generated, with user-edited flags)
 └─ intent: description text, structured spec, decisions[] (question, options, chosen, recommended)
```
Every mutation goes through a named `DesignEdit`, which enforces rules such as part locks and either applies completely or not at all.
- **Undo** restores snapshots of the whole design. The design is a value type with copy-on-write storage, so a snapshot shares everything an edit didn't touch.
- **AI proposals** will be computed as an ID-based diff between the current design and the proposed one. A diff stays correct however the proposal was produced, and it gives the per-item accept/reject list.

---

## 8. Component library

The library lives in a **separate GitHub repo** (`simplePCB-library`): parts, modules, 3D models and Component Knowledge.
- The app downloads updates as static files. No server is needed.
- The community contributes through pull requests. CI checks each one: schema validation, footprint vs. datasheet dimension checks, 3D model present, and Component Knowledge that matches the pin list.

Sources:
1. **KiCad official libraries** (CC-BY-SA 4.0 with a design exception): footprints, symbols and 3D, imported and converted to USDZ.
2. **Curated modules**: CM4/CM5, StepStick drivers (A4988, TMC2208/2209), ESP32 modules, Pico, common BMS/charger/buck modules. Each has its socket footprint plus a full 3D model.
3. **LCSC/JLCPCB catalog**: stock, price and "basic part" flags, so the AI prefers cheap, in-stock, assembly-friendly parts (API terms to verify).
4. **User parts**: footprint generators, STEP drop-in, datasheet-to-knowledge.

---

## 9. Routing strategy
- **v1 (needed for the CM5 example):** gridded A* with negotiated-congestion rip-up and reroute; **2 and 4 layers**; plane layers; netclass widths and clearances; current-sized power traces and pours; differential pairs for USB 2.0; via stitching.
- **v1 interactive:** walkaround routing, dragging, via placement, length readout.
- **v2:** push-and-shove, length matching, 45° optimizer, 6+ layers.
- **Benchmark:** Freerouting (GPL-3, license-compatible) via Specctra DSN, used to measure our router. It isn't bundled because it needs Java, which would break the standalone goal.
- **Reference:** KiCad's push-and-shove router (GPL-3) can be studied, and code can be ported where it helps, with attribution. This is legal because both projects are GPL-3.

---

## 10. AI model strategy

### Do we need to train our own PCB model? **No, not for v1, and probably not for the core.**
- **Most of the hard work isn't LLM work.** Placement, pin assignment, routing, DRC/ERC and current sizing are geometry and optimization problems. Classical algorithms solve them exactly, and an LLM would do them worse. These are the parts that make or break the product.
- **The LLM's job is reasoning.** It turns intent into a spec, picks parts, decides support circuitry and reads datasheets. Frontier models are already strong at this, provided they are grounded in verified Component Knowledge and kept in check by deterministic validation.
- **There isn't enough good training data.** Public PCB designs are few, unevenly licensed and of uneven quality. A model trained on them would likely do worse than a frontier model with our tools and rules.
- **The competitive moat is the system around the model:** Component Knowledge, Rule Packs, the eval suite and the router. Models will keep getting better and cheaper, and the architecture lets us switch to newer ones.

### Model tiering (default: Claude, via the `LLMProvider` layer)
| Task | Model | Why |
|---|---|---|
| Spec + circuit completion + Decision Cards (the START reasoning) | **Claude Opus 5.5** (default since 2026-10-30: prompts tuned on it, lower cost; Fable 5.1 selectable) | hardest reasoning, few calls per design, correctness matters most |
| Datasheet → Component Knowledge (offline pipeline) | Fable 5.1 extraction + Sonnet 5.5 cross-check | accuracy; disagreements go to human review |
| Chat edits, repair-loop iterations | Sonnet 5.5 | good reasoning at lower cost/latency |
| Description → board spec / part list parsing, search query rewriting | Haiku 5.5 | fast, cheap, simple structure |

- **Bring your own key:**
  - Settings → AI: choose a provider, paste a key (stored in Keychain) and choose models per tier. The defaults come from the eval results.
  - The app calls the provider directly; nothing passes through our servers.
  - Before START, the app shows an **estimated token cost** and afterwards the actual usage.
  - Prompt caching is used to keep Component Knowledge context cheap.
- **OpenAI or others:** I don't have reliable details on "OpenAI Astra". The `LLMProvider` layer (tool calling + structured output) means any provider can be added and run through the **same eval suite**. We pick the model based on scores, not marketing. Eval results are published in the repo, so users can see how each provider scores.
- **Evals from day 1** (`Evals/`): 30–50 reference designs, including the §6 CM5 board, with automatic graders. They check that ERC is clean, required externals are present, the power tree is correct, current budget holds, the right Decision Cards were asked and the cost is reasonable. Every model or prompt change has to pass before it ships.

### When training *might* make sense later
- Fine-tuning a small model for high-volume cheap tasks, such as part search ranking.
- Learned placement and routing heuristics (reinforcement learning on our own router), trained on accumulated designs.
- Training data could come from users' corrections to AI proposals, **opt-in only**.

---

## 11. Product quality: open source, but release-grade

Open source (GPL-3.0), held to the quality bar of a commercial product:

- **Standalone app:** no KiCad, Java or Python required. Editing, DRC, routing and export run locally. AI features need internet + the user's API key. Offline AI is not a goal.
- **No backend:**
  - AI goes directly to the provider with the user's key.
  - Library updates come from the `simplePCB-library` GitHub repo as static files.
  - Crash reports are opt-in, via an open-source-tier crash-reporting service.
  - Running cost to the project is just the Apple Developer account, which is needed for signing and notarization.
  - An optional hosted service, for users without a key, can be added later behind the same `LLMProvider` layer without changing the app's design.
- **Open-source project hygiene:**
  - GPL-3.0 `LICENSE`, `CONTRIBUTING.md`, code of conduct, issue/PR templates
  - CI on every PR (build, unit tests, eval smoke tests with recorded AI responses, so CI needs no API key)
  - DCO sign-off for contributions
  - public roadmap
  - published eval results
- **Licensing hygiene:**
  - GPL-3.0 app
  - OpenCascade (LGPL) in the helper process
  - Clipper2 (Boost license)
  - KiCad library under CC-BY-SA 4.0 with attribution
  - third-party notices screen
- **Correctness of outputs:**
  - Gerber/Excellon are verified against independent viewers and by fab upload tests (JLCPCB, PCBWay)
  - round-trip tests of the file format
  - DRC is cross-checked against reference boards
- **Quality bar:**
  - crash-free sessions target ≥ 99.5 %
  - autosave + document versions
  - undo for every action
  - the 200×100 board stays at 120 fps
  - large-board performance tests
- **Product polish:**
  - onboarding with example boards
  - built-in docs
  - keyboard-first workflows
  - accessibility (VoiceOver for inspectors)
  - localization-ready strings
- **Safety:**
  - battery and mains Rule Packs are mandatory
  - clear "AI-generated: review before manufacturing" status
  - GPL no-warranty notice shown in the app

---

## 12. Phases & milestones

Rough sizing assumes one developer working with AI assistance.

| # | Phase | Deliverable | Est. |
|---|---|---|---|
| 0 | **Foundations** | Xcode project + packages, core model, commands/undo, `.spcb` save/load, tests | 1–2 wk |
| 1 | **Board + 3D placement** | **design pass first** (main window, Describe/Arrange/Start flow, design system; approved before building), board spec (W×H, holes, DXF), 3D + 2D views, drag/rotate/flip/lock, edge snapping, collision checks, KiCad library import, first curated modules (CM5, StepStick) | 5–7 wk |
| 2 | **Manual electrical core** | nets, ratsnest, manual routing, vias, pours, DRC + fab presets, Gerber/Excellon/BOM/CPL → usable without AI | 4–6 wk |
| 3 | **Describe → parts → 3D** | text → board spec + part list, Decision Cards UI, auto first arrangement | 3–4 wk |
| 4 | **START v1: circuit** | spec → support parts → netlist via tool calls, Rule Packs (power, battery, motor, USB, digital), ERC/repair loop, change list | 5–7 wk |
| 5 | **Optimization** | support-part placement, pin assignment, re-run respecting locks | 3–4 wk |
| 6 | **Schematic** | readable auto schematic, two-way editing, PDF export | 4–6 wk |
| 7 | **Autorouter v1** | 2/4-layer router, planes, pours, current-sized power, USB diff pair | 5–7 wk |
| — | **Milestone A** | ESP32-C3 sensor board (2-layer, small) end-to-end, 0 DRC errors, gerbers accepted by JLCPCB | |
| — | **Milestone B (flagship)** | **CM5 dual-stepper 4S board from §6** end-to-end with "Accept all recommended" | |
| 8 | **Provider & library infrastructure** | AI settings (BYOK, providers, model tiers, cost estimate), `simplePCB-library` repo with CI validation + in-app updates (can run in parallel from Phase 4) | 2–3 wk |
| 9 | **Release hardening** | Gerber verification + fab upload tests, performance, crash reporting, onboarding, docs, notarization, Sparkle, Homebrew, public beta | 8–12 wk |
| — | **1.0 release** | | |
| 10 | **Post-1.0** | push-and-shove, length matching, STEP assembly export, KiCad import/export, LCSC stock, 6+ layers | ongoing |

Each phase ends with something runnable that can be demoed. The AI is built on a deterministic tool that already works on its own (Phase 2). The eval suite grows with Phases 4–7.

**Realistic timeline to a release-grade 1.0:**
- one developer with AI assistance: about 14–18 months
- a team of 3–4 (app/rendering, routing/geometry, AI/knowledge): about 9–12 months
- open-source contributors, especially for the library and Component Knowledge, can shorten this after the first public beta

The router and the Component Knowledge are the longest poles.

---

## 13. Risks
| Risk | Mitigation |
|---|---|
| AI produces wrong circuits | grounded Component Knowledge, tool-only netlist edits, deterministic ERC, rule citations, review diff |
| **Li-ion and high-current safety** | battery Rule Pack is mandatory (protection, fuse, NTC); "none" options marked as not recommended with a warning; current budget check; clear "review before manufacturing" status |
| Library breadth | KiCad libs on day 1, curated modules, datasheet-to-part, LCSC catalog |
| Autorouter quality | scoped to 2–4 layers / ≤150 parts in v1; strong interactive tools; benchmarked against Freerouting internally |
| AI cost per design (paid by the user) | model tiering, prompt caching, partial re-runs, cost estimate shown before START |
| AI provider dependency | `LLMProvider` abstraction + eval suite → can switch providers in days |
| Bad community library contributions | CI validation, maintainer review, "verified" flag on curated parts that the AI prefers |
| Generated schematics unreadable | block-based layout, net labels, user rearrangement preserved |
| STEP/OpenCascade weight | helper process; pre-converted USDZ |
| Scope creep | Milestones A and B are the acceptance tests; nothing else until they pass |
| Licensing | GPL-3.0 throughout; every dependency checked for GPL-3 compatibility; KiCad library attribution |

---

## 14. Decisions

**Made:**
- **Open source, GPL-3.0**, standalone native Mac app, release-grade quality
- **Bring your own API key, no backend.** AI calls go directly from the app; offline AI is not required.
- **No custom model training**; frontier models are chosen by eval results
- **MVP (Milestone A):** 2-layer boards, up to about 100 parts. The 4-layer router follows for Milestone B (the CM5 board).
- **Minimum macOS 26**

**Open (not blocking Phase 0):**
- Product name: "simplePCB" for now (owner's decision, 2026-10-30); it can still change before the first public release. Shortlist with free .com/.app/GitHub as of 2026-10-29: Tracefern, Tracesprout, Boardotter, Boardtrellis, Boardheron, Traceglade, Boardwren. "Fiducial" was dropped (fiducial.com belongs to an accounting group, so there's a trademark risk).
- GitHub org/repo name

---

## 15. Status

### Done (as of 2026-10-30)

**Phase 0, foundations:** core model, units, geometry, undoable edits, `.spcb` format, CI.

**Phase 1, board + 3D placement:**
- 2D canvas (Core Graphics; Metal deferred until profiling shows a need): pan/zoom, select, marquee, drag with snapping, rotate/flip/lock, context menu, drag-and-drop from the library.
- RealityKit 3D view with real KiCad models and studio lighting.
- DXF outline import (lines, arcs, polylines with bulges, splines, units, holes and cutouts).
- KiCad footprint and symbol importers.
- STEP → mesh converter (OpenCascade).
- Bundled library of 85 parts: 71 with symbols, 65 with 3D models, and modules (Raspberry Pi CM5/CM4 verified against the official IO board, StepStick, Pico, Nano, ESP32-C3 DevKit).

**Phase 2, manual electrical core:**
- Nets, interactive 45° router with vias, copper pours (Clipper2 booleans, thermal relief, priorities).
- DRC with fab profiles (JLCPCB, PCBWay, OSH Park) and a live ratsnest.
- ERC from symbol pin types.
- Gerber X2 / Excellon / BOM / CPL export; verified in gerbv.

**Phase 3, Describe → parts → 3D:**
- Claude client: streaming, retries, refusal fallbacks, cost tracking.
- Design planner: board spec, library parts, placeholders, Decision Cards.
- Part arranger, with edge parts facing outward.
- Describe card and settings (API key in Keychain).

**Phase 4, Start v1:**
- Circuit designer: Claude adds support parts and wires everything through tools, chooses pins with pin positions in view, and the ERC gates it.
- Ground pours, report card, and the whole run as one undoable step.

**Polish:**
- App icon, built-in guide, inline notices instead of alerts, background analysis.
- Snapshot self-test mode (`--snapshot <dir>`) that renders UI scenarios offscreen, including 3D.

**Phase 5, schematic (first version):**
- Readable schematics generated from the design: functional blocks, support parts next to the pins they serve, power symbols, labels across blocks, multi-unit symbols, multiple sheets.
- A connectivity verifier proves each generated schematic matches the netlist.
- Schematic view in the app (⌘3): drag symbols, R to rotate, Tidy Up to start over. Hand placements are saved in the design and survive regeneration; PDF export.

**Phase 6, autorouter:**
- Gridded A* with negotiated congestion on 2–6 layers: pad escapes into 0.4 mm QFNs, wider power and ground, ground-pour via drops, 45° cleanup.
- 290 connections route in about 0.7 s in release, every test board completely and clean under the DRC.
- Used by Start and by Design › Autoroute (⌥⌘R).

**3D arranging:**
- The 3D view owns its orbit camera, so parts can be dragged across the board in 3D (snapped, whole selection), with orbit, pan, zoom and reset.
- Pointer input is an AppKit layer over the RealityView. `make selftest` checks that the live view draws with the app's camera and that a mouse drag moves a part, plus menus, Undo titles, routing and export.
- `make release` also writes a Homebrew cask.

**AI evaluation and tuning (2026-10-30):**
- Evals run on a Claude subscription through headless Claude Code with the app's own prompts and tools (`--via claude-code`).
- Four Opus 5.5 passes over the three golden boards, fixing what each one showed: duplicate mounting holes, a question budget, an arranger that let small parts take a large module's spot and silently overlapped parts, support parts placed far from their pins (now tidied after wiring), and library gaps (4S charger and BMS, pack MOSFETs, USB PD trigger, 5 V/4 A buck, balance connector, high-current inductors, 24 V TVS, small ESD diode, single-cell protection).
- Last full pass 58/59 checks; the remaining failure (an over-full 25 × 20 mm board) is fixed by planning approximate sizes with room for support parts, and that case now passes 16/16.

**Schematic pages:** blocks that don't fit the rest of a sheet let later ones use the space (the CM5 board: 4 sheets to 3), and blocks are named by function (Charger, USB-C PD, Battery protection, ESD protection, MOSFETs).

**End to end on evaluation output (2026-10-30):** the CM5 + 4S design Start produced (96 parts, 77 nets) routes completely in 26 s with 0 DRC violations, and its 4-sheet schematic generates in 0.1 s with 0 connectivity mismatches. Routing the smaller boards found edge switches with copper 0.3 mm from the edge, now fixed in the arranger.

**Ordering:** File › Order from PCBWay… (and the toolbar's Order button) uploads the manufacturing files and opens a filled-in order page. Live-tested 2026-10-30 with the 100 × 100 mm board: PCBWay accepted the upload and its gerber check read "4 layers board of 100 x 100 mm".

**Dimensions (Fusion style):** the Dimension tool (D) sets an exact distance between a part's edge or center and a board edge or center, a mounting hole or another part. Dimensions stay on the board and drive both ways: typing a value moves the part, moving the reference (resizing the board, moving the other part) moves the part along, and dragging the part updates the value. Locked parts show an unmet dimension in red.

**Hardening (2026-10-30, later):**
- Factory files checked with an independent gerber reader (gerbonara): layers, drills and outline of the 100 × 100 board read back as designed. Pick-and-place now gives each part's pad centroid (KiCad's through-hole connectors have their origin on pin 1).
- Release-build timing on real boards: routing 2–4 s (71–96 parts, 100% routed), pour fill plus DRC about 60 ms.
- An independent code review of the recent features; every finding fixed.
- Five new evaluation boards (LED strip controller, CAN node, RS485 relay board, USB hub, 3D-printer mainboard). First pass: CAN 15/15, printer 14/16, hub 11/13, LED 15/17, RS485 9/14; the gaps were library parts (now 110 parts: relays, RS485/CAN transceivers, USB hub and power switch, level shifters, flash, more connectors) and the planner listing support parts. After fixes (library, planner leaving support parts to Start and checking the parts fit, arranger spreading connectors over edges, fitting around courtyards' real shape and placing large parts first): CAN 15/15, printer 16/16, hub 13/13, RS485 14/14 (the planner now offers a bigger board when the parts can't fit), LED 16/17 (support parts crowd its 60 × 40 board).
- Routing: every evaluation board now routes completely with a clean DRC, the dense USB hub (QFN-36 on 4 layers) and printer mainboard included; negotiation waits out longer stalls and retries with what's left routed first. `make routebench` routes six of these boards from scratch, with the ground pours Start adds, as a regression check (release build: 0.2–6.5 s each). Vias keep a millimeter off fine-pitch pins so their traces can get out. The USB hub is at the edge of what fits: variants of its layout can still leave one QFN pin to finish by hand.

**Parts library at KiCad scale (2026-10-30):**
- 30,086 parts: the 110 curated parts (unchanged ids, still first in search and the only ones the planner lists in its prompt) plus 29,976 imported in bulk from KiCad 10.0.8: every symbol whose pins fit its default footprint, multi-package chips (LM358, 74HC595, 4017 …) in up to three common packages each, and generic resistors, capacitors, inductors, LEDs, diodes, crystals, buttons and connectors (`Conn_01xNN`/`02xNN`, USB, cards …) on every matching KiCad footprint. Power flags, graphics, simulation models, obsolete parts and footprints that don't import are left out.
- Stored as a part pack (`Resources/Parts`, 12 MB): a compressed text index loaded at launch (about 0.1 s in Release), footprints and symbols decoded on first use. Search over all parts takes 3–6 ms (Release); value words ("10k", "100nF") no longer block a match.
- 3D: STEP models converted for the 1,400 most used footprints within a 45 MB budget (meshes are now LZFSE-compressed, 4× smaller); 58% of parts show a real model, the rest a box sized from the footprint's fabrication outline. The app bundle went from 21 MB to 75 MB (Debug).
- The planner gets extended parts matching part numbers in the request; the circuit designer's `search_library` covers everything and marks curated parts.
- New category "ICs" for amplifiers, logic, interface, memory and other non-processor chips.

### Next
- Ask PCBWay to approve simplePCB's use of the plug-in upload (or join their partner API) before the public release.
- An API-path evaluation run before the first release (tuning ran through Claude Code on a subscription).
- Release hardening, waiting on the owner: Developer ID signing and notarization, Sparkle (needs public downloads and an update-signing key the owner holds), submitting the cask once the repo is public.

### Known issues
- `ReferenceFileDocument` is scheduled for deprecation. Its replacement, `Document`, needs macOS 27; migrate if the minimum OS moves to 27.
