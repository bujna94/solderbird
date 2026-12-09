import PCBCore
@testable import PCBSchematic
import Testing

struct PaginationTests {
    /// A block too tall for the rest of a page doesn't strand the space: a
    /// smaller block after it fills that space first (an evaluation board's
    /// schematic used a third of its first sheet).
    @Test func smallerBlocksFillSpaceALargeOneCannotUse() {
        let area = Sheet(title: "", size: .a3).drawingArea
        let wide = Rect(.zero, Point(x: area.width * 0.9, y: area.height * 0.4))
        let tall = Rect(.zero, Point(x: area.width * 0.5, y: area.height * 0.8))
        let small = Rect(.zero, .mm(60, 40))
        let pages = SchematicGenerator.paginate(frames: [wide, tall, small], fixed: [:], previousSizes: [])
        #expect(pages.placements.map(\.0) == [0, 1, 0])
        #expect(pages.sizes.count == 2)
    }

    /// A block taller than an A3 page (a microcontroller with a long column
    /// of pull-ups) gets a larger page instead of running off the sheet, and
    /// the other blocks stay on A3.
    @Test func aBlockTooBigForA3GetsALargerPage() {
        let a3 = Sheet(title: "", size: .a3).drawingArea
        let small = Rect(.zero, .mm(60, 40))
        let huge = Rect(.zero, Point(x: a3.width * 0.6, y: a3.height * 1.3))
        let pages = SchematicGenerator.paginate(frames: [small, huge], fixed: [:], previousSizes: [])
        #expect(pages.sizes == [.a3, .a2])
        let (sheet, offset) = pages.placements[1]
        let placed = Rect(huge.min + offset, huge.max + offset)
        let area = Sheet(title: "", size: pages.sizes[sheet]).drawingArea
        #expect(placed.min.x >= area.min.x && placed.min.y >= area.min.y)
        #expect(placed.max.x <= area.max.x && placed.max.y <= area.max.y)
    }
}
