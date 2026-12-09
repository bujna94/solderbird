extension Design {
    /// Ready-made designs used for tests and the "New from Example" menu.
    public enum Examples {
        /// The flagship board from the plan: 200 × 100 mm with an M3 hole in
        /// each corner, 10 mm from the edges. Parts arrive with the library in
        /// Phase 1.
        public static var cm5MotorController: Design {
            var board = Board.rectangular(width: .mm(200), height: .mm(100), cornerRadius: .mm(1))
            board.holes = board.cornerHolePositions(inset: .mm(10)).map {
                MountingHole(position: $0, diameter: .mm(3.2))
            }
            board.stackup = .fourLayer

            let intent = Intent(
                description: """
                    Board 200×100 mm, 4 mounting holes 3 mm, 10 mm from the edges in the corners. \
                    In the middle a Raspberry Pi CM5. 2× TMC2208 modules connected to GPIO, \
                    connectors for 2 NEMA 17 motors, battery management for 4S 18650, \
                    RGB LED, USB-C charging port.
                    """,
                decisions: [
                    Decision(
                        id: "mounting-hole-size",
                        question: "The mounting holes are \"3 mm\". Which size should they be?",
                        options: [
                            .init(id: "m3-clearance", title: "3.2 mm, unplated, for M3 screws", detail: "Standard clearance so an M3 screw slides through."),
                            .init(id: "exact", title: "Exactly 3.0 mm", detail: "Tight fit; M3 screws may not pass after plating tolerances."),
                            .init(id: "plated-ground", title: "3.2 mm, plated with a ground ring", detail: "Connects the mounting screws to ground."),
                        ],
                        recommended: "m3-clearance"
                    ),
                    Decision(
                        id: "layer-count",
                        question: "How many copper layers?",
                        options: [
                            .init(id: "4", title: "4 layers", detail: "Dense CM5 connectors, solid ground and power planes, high current."),
                            .init(id: "2", title: "2 layers", detail: "Cheaper, but CM5 fan-out and power routing get much harder."),
                        ],
                        recommended: "4"
                    ),
                ]
            )
            return Design(board: board, intent: intent)
        }
    }
}
