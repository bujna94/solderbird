import PCBCore

/// The 3D mesh of a bare board, cached for the last board shown.
@MainActor
enum BoardMeshProvider {
    private static var cached: (board: Board, mesh: MeshAsset)?

    static func mesh(for board: Board) -> MeshAsset {
        if let cached, cached.board == board { return cached.mesh }
        let mesh = board.mesh()
        cached = (board, mesh)
        return mesh
    }
}
