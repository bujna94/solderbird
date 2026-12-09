// The triangulation below is a Swift port of earcut by Mapbox
// (https://github.com/mapbox/earcut), used under the ISC license:
//
//     ISC License
//
//     Copyright (c) 2016, Mapbox
//
//     Permission to use, copy, modify, and/or distribute this software for any purpose
//     with or without fee is hereby granted, provided that the above copyright notice
//     and this permission notice appear in all copies.
//
//     THE SOFTWARE IS PROVIDED "AS IS" AND ISC DISCLAIMS ALL WARRANTIES WITH REGARD TO
//     THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS.
//     IN NO EVENT SHALL ISC BE LIABLE FOR ANY SPECIAL, DIRECT, INDIRECT, OR
//     CONSEQUENTIAL DAMAGES OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA
//     OR PROFITS, WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
//     ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
//
// The port is part of simplePCB and, as a whole, distributed under GPL-3.0-or-later.

/// Splits polygons with holes into triangles, for filling board and copper
/// shapes in 3D.
public enum Triangulation {
    /// Triangulates a simple polygon with holes using ear clipping.
    ///
    /// `rings[0]` is the outer boundary and every further ring is a hole. Rings
    /// can wind either way and must not repeat their first point at the end.
    /// Coordinates are unitless, so any consistent unit works.
    ///
    /// Returns indices into the rings flattened in order (all of `rings[0]`,
    /// then `rings[1]`, and so on), three per triangle. Every triangle is
    /// counter-clockwise with Y up, whatever the input winding, so it faces +Z.
    ///
    /// Bad input (collinear or duplicate points, zero area, touching or slightly
    /// self-intersecting rings) never traps or loops; the result is then a
    /// best effort and may leave gaps. Non-finite coordinates give no triangles.
    public static func triangulate(_ rings: [[SIMD2<Double>]]) -> [Int] {
        guard let outer = rings.first, outer.count >= 3 else { return [] }
        guard rings.allSatisfy({ $0.allSatisfy { $0.x.isFinite && $0.y.isFinite } }) else { return [] }

        var earcut = Earcut()
        let vertexCount = rings.reduce(0) { $0 + $1.count }
        earcut.nodes.reserveCapacity(vertexCount + 2 * rings.count)
        earcut.triangles.reserveCapacity(3 * (vertexCount + 2 * rings.count))

        var ringStarts: [Int] = []
        var offset = 0
        for ring in rings {
            ringStarts.append(offset)
            offset += ring.count
        }

        guard var outerNode = earcut.linkedList(outer, firstIndex: 0, counterClockwise: true) else { return [] }
        if earcut.nodes[outerNode].next == earcut.nodes[outerNode].prev { return [] }
        if rings.count > 1 {
            outerNode = earcut.eliminateHoles(Array(rings.dropFirst()), firstIndices: Array(ringStarts.dropFirst()), outerNode: outerNode)
        }

        // Spatial hashing only pays off once there are enough points that the
        // naive "is any other vertex inside this ear" scan dominates.
        if vertexCount > 80 {
            var minX = outer[0].x, minY = outer[0].y
            var maxX = minX, maxY = minY
            for point in outer {
                minX = min(minX, point.x)
                minY = min(minY, point.y)
                maxX = max(maxX, point.x)
                maxY = max(maxY, point.y)
            }
            let size = max(maxX - minX, maxY - minY)
            earcut.minX = minX
            earcut.minY = minY
            earcut.invSize = size != 0 ? 32767 / size : 0
        }

        earcut.earcutLinked(outerNode, pass: 0)
        return earcut.triangles
    }

    /// Twice the signed area of a ring: positive when counter-clockwise with Y up.
    static func doubleSignedArea(_ ring: [SIMD2<Double>]) -> Double {
        guard var previous = ring.last else { return 0 }
        var sum = 0.0
        for point in ring {
            sum += previous.x * point.y - point.x * previous.y
            previous = point
        }
        return sum
    }
}

/// Earcut's working state. The circular doubly linked lists live in one array
/// and link by index, which avoids reference counting on every step and keeps
/// debug builds fast.
private struct Earcut {
    struct Node {
        /// Index of the vertex in the caller's flattened rings. Bridges between
        /// rings duplicate nodes, so several nodes can share one.
        var i: Int
        var x: Double
        var y: Double
        var prev: Int = none
        var next: Int = none
        /// Z-order curve value, 0 until computed.
        var z: Int = 0
        /// Neighbors in z-order, for finding points near an ear quickly.
        var prevZ: Int = none
        var nextZ: Int = none
        /// A lone point (a degenerate hole) that filtering must not remove.
        var steiner = false
    }

    static let none = -1

    var nodes: [Node] = []
    var triangles: [Int] = []
    var minX = 0.0
    var minY = 0.0
    /// Scale from coordinates to the 15-bit z-order grid, or 0 to skip hashing.
    var invSize = 0.0

    // MARK: Building rings

    /// Links a ring into a circular list wound as requested and returns its
    /// last node, or nil for an empty ring.
    mutating func linkedList(_ ring: [SIMD2<Double>], firstIndex: Int, counterClockwise: Bool) -> Int? {
        var last: Int?
        if counterClockwise == (Triangulation.doubleSignedArea(ring) > 0) {
            for (offset, point) in ring.enumerated() {
                last = insertNode(firstIndex + offset, point, after: last)
            }
        } else {
            for (offset, point) in ring.enumerated().reversed() {
                last = insertNode(firstIndex + offset, point, after: last)
            }
        }
        if let node = last, equals(node, nodes[node].next) {
            removeNode(node)
            last = nodes[node].next
        }
        return last
    }

    /// Removes duplicate and collinear points between `start` and `end`.
    mutating func filterPoints(_ start: Int, _ end: Int? = nil) -> Int {
        var end = end ?? start
        var p = start
        var again: Bool
        repeat {
            again = false
            let node = nodes[p]
            if !node.steiner && (equals(p, node.next) || area(node.prev, p, node.next) == 0) {
                removeNode(p)
                p = node.prev
                end = p
                if p == nodes[p].next { break }
                again = true
            } else {
                p = node.next
            }
        } while again || p != end
        return end
    }

    // MARK: Ear clipping

    /// Cuts ears off the polygon until none are left. When no ear can be found,
    /// later passes clean up the polygon in increasingly drastic ways; each pass
    /// either removes nodes or gives up, which is what guarantees termination.
    mutating func earcutLinked(_ start: Int?, pass: Int) {
        guard var ear = start else { return }
        if pass == 0 && invSize != 0 {
            indexCurve(ear)
        }

        var stop = ear
        while nodes[ear].prev != nodes[ear].next {
            let prev = nodes[ear].prev
            let next = nodes[ear].next

            if invSize != 0 ? isEarHashed(ear) : isEar(ear) {
                triangles.append(nodes[prev].i)
                triangles.append(nodes[ear].i)
                triangles.append(nodes[next].i)
                removeNode(ear)
                // Skipping the next vertex leads to fewer sliver triangles.
                ear = nodes[next].next
                stop = ear
                continue
            }

            ear = next
            if ear == stop {
                switch pass {
                case 0:
                    earcutLinked(filterPoints(ear), pass: 1)
                case 1:
                    let cured = cureLocalIntersections(filterPoints(ear))
                    earcutLinked(cured, pass: 2)
                default:
                    splitEarcut(ear)
                }
                break
            }
        }
    }

    func isEar(_ ear: Int) -> Bool {
        let a = nodes[nodes[ear].prev], b = nodes[ear], c = nodes[b.next]
        if area(a, b, c) >= 0 { return false } // Reflex, so not an ear.

        let x0 = min(a.x, b.x, c.x), y0 = min(a.y, b.y, c.y)
        let x1 = max(a.x, b.x, c.x), y1 = max(a.y, b.y, c.y)

        var p = c.next
        while p != b.prev {
            let node = nodes[p]
            if node.x >= x0 && node.x <= x1 && node.y >= y0 && node.y <= y1
                && pointInTriangleExceptFirst(a, b, c, node)
                && area(nodes[node.prev], node, nodes[node.next]) >= 0 {
                return false
            }
            p = node.next
        }
        return true
    }

    func isEarHashed(_ ear: Int) -> Bool {
        let aIndex = nodes[ear].prev, cIndex = nodes[ear].next
        let a = nodes[aIndex], b = nodes[ear], c = nodes[cIndex]
        if area(a, b, c) >= 0 { return false }

        let x0 = min(a.x, b.x, c.x), y0 = min(a.y, b.y, c.y)
        let x1 = max(a.x, b.x, c.x), y1 = max(a.y, b.y, c.y)
        let minZ = zOrder(x0, y0)
        let maxZ = zOrder(x1, y1)

        func blocks(_ index: Int) -> Bool {
            let node = nodes[index]
            return node.x >= x0 && node.x <= x1 && node.y >= y0 && node.y <= y1
                && index != aIndex && index != cIndex
                && pointInTriangleExceptFirst(a, b, c, node)
                && area(nodes[node.prev], node, nodes[node.next]) >= 0
        }

        // Only points whose z-order falls in the ear's bounding box range can
        // be inside it; walk outward from the ear in both directions.
        var p = b.prevZ
        var n = b.nextZ
        while p != Self.none && nodes[p].z >= minZ && n != Self.none && nodes[n].z <= maxZ {
            if blocks(p) { return false }
            p = nodes[p].prevZ
            if blocks(n) { return false }
            n = nodes[n].nextZ
        }
        while p != Self.none && nodes[p].z >= minZ {
            if blocks(p) { return false }
            p = nodes[p].prevZ
        }
        while n != Self.none && nodes[n].z <= maxZ {
            if blocks(n) { return false }
            n = nodes[n].nextZ
        }
        return true
    }

    /// Clips small self-intersections, where two edges one apart cross.
    mutating func cureLocalIntersections(_ start: Int) -> Int {
        var start = start
        var p = start
        repeat {
            let a = nodes[p].prev
            let b = nodes[nodes[p].next].next
            if !equals(a, b) && intersects(a, p, nodes[p].next, b) && locallyInside(a, b) && locallyInside(b, a) {
                triangles.append(nodes[a].i)
                triangles.append(nodes[p].i)
                triangles.append(nodes[b].i)
                removeNode(p)
                removeNode(nodes[p].next)
                p = b
                start = b
            }
            p = nodes[p].next
        } while p != start
        return filterPoints(p)
    }

    /// Last resort: split the polygon along any valid diagonal and triangulate
    /// both halves separately.
    mutating func splitEarcut(_ start: Int) {
        var a = start
        repeat {
            var b = nodes[nodes[a].next].next
            while b != nodes[a].prev {
                if nodes[a].i != nodes[b].i && isValidDiagonal(a, b) {
                    var c = splitPolygon(a, b)
                    a = filterPoints(a, nodes[a].next)
                    c = filterPoints(c, nodes[c].next)
                    earcutLinked(a, pass: 0)
                    earcutLinked(c, pass: 0)
                    return
                }
                b = nodes[b].next
            }
            a = nodes[a].next
        } while a != start
    }

    // MARK: Holes

    /// Joins every hole to the outer ring with a two-way bridge, turning the
    /// polygon into a single ring.
    mutating func eliminateHoles(_ holes: [[SIMD2<Double>]], firstIndices: [Int], outerNode: Int) -> Int {
        var queue: [Int] = []
        for (hole, firstIndex) in zip(holes, firstIndices) {
            guard let list = linkedList(hole, firstIndex: firstIndex, counterClockwise: false) else { continue }
            if list == nodes[list].next {
                nodes[list].steiner = true
            }
            queue.append(leftmost(list))
        }
        // Left to right, so each bridge only has to look left at rings that are
        // already merged.
        queue.sort { compareXYSlope($0, $1) < 0 }

        var outerNode = outerNode
        for hole in queue {
            outerNode = eliminateHole(hole, outerNode)
        }
        return outerNode
    }

    func compareXYSlope(_ a: Int, _ b: Int) -> Double {
        let p = nodes[a], q = nodes[b]
        var result = p.x - q.x
        // When the leftmost points of two holes meet, order them
        // counter-clockwise so the bridge always lands where they touch.
        if result == 0 {
            result = p.y - q.y
            if result == 0 {
                let pNext = nodes[p.next], qNext = nodes[q.next]
                let pSlope = (pNext.y - p.y) / (pNext.x - p.x)
                let qSlope = (qNext.y - q.y) / (qNext.x - q.x)
                result = pSlope - qSlope
            }
        }
        return result
    }

    mutating func eliminateHole(_ hole: Int, _ outerNode: Int) -> Int {
        guard let bridge = findHoleBridge(hole, outerNode) else { return outerNode }
        let bridgeReverse = splitPolygon(bridge, hole)
        _ = filterPoints(bridgeReverse, nodes[bridgeReverse].next)
        return filterPoints(bridge, nodes[bridge].next)
    }

    /// David Eberly's method: cast a ray left from the hole's leftmost point,
    /// then pick the outer vertex it can see with the smallest angle to the ray.
    func findHoleBridge(_ hole: Int, _ outerNode: Int) -> Int? {
        let h = nodes[hole]
        let hx = h.x, hy = h.y
        var qx = -Double.infinity
        var m: Int?

        if equals(hole, outerNode) { return outerNode }
        var p = outerNode
        repeat {
            let node = nodes[p], next = nodes[node.next]
            if equals(hole, node.next) {
                return node.next
            } else if hy <= node.y && hy >= next.y && next.y != node.y {
                let x = node.x + (hy - node.y) * (next.x - node.x) / (next.y - node.y)
                if x <= hx && x > qx {
                    qx = x
                    m = node.x < next.x ? p : node.next
                    // The hole touches the segment; take its leftmost end.
                    if x == hx { return m }
                }
            }
            p = node.next
        } while p != outerNode

        guard var best = m else { return nil }

        // Any vertex inside the triangle (hole point, ray hit, candidate) would
        // block the bridge; the one closest in angle to the ray is visible.
        let stop = best
        let mx = nodes[best].x, my = nodes[best].y
        var tanMin = Double.infinity
        p = best
        repeat {
            let node = nodes[p]
            if hx >= node.x && node.x >= mx && hx != node.x
                && pointInTriangle(hy < my ? hx : qx, hy, mx, my, hy < my ? qx : hx, hy, node.x, node.y) {
                let tan = abs(hy - node.y) / (hx - node.x)
                if locallyInside(p, hole)
                    && (tan < tanMin || (tan == tanMin && (node.x > nodes[best].x || (node.x == nodes[best].x && sectorContainsSector(best, p))))) {
                    best = p
                    tanMin = tan
                }
            }
            p = node.next
        } while p != stop
        return best
    }

    /// Whether the sector at `m` contains the sector at `p`, both at the same point.
    func sectorContainsSector(_ m: Int, _ p: Int) -> Bool {
        area(nodes[m].prev, m, nodes[p].prev) < 0 && area(nodes[p].next, m, nodes[m].next) < 0
    }

    func leftmost(_ start: Int) -> Int {
        var p = start
        var best = start
        repeat {
            let node = nodes[p]
            if node.x < nodes[best].x || (node.x == nodes[best].x && node.y < nodes[best].y) {
                best = p
            }
            p = node.next
        } while p != start
        return best
    }

    // MARK: Z-order hashing

    /// Links the ring's nodes in z-order so `isEarHashed` can find nearby points.
    mutating func indexCurve(_ start: Int) {
        var p = start
        repeat {
            if nodes[p].z == 0 {
                nodes[p].z = zOrder(nodes[p].x, nodes[p].y)
            }
            nodes[p].prevZ = nodes[p].prev
            nodes[p].nextZ = nodes[p].next
            p = nodes[p].next
        } while p != start
        nodes[nodes[p].prevZ].nextZ = Self.none
        nodes[p].prevZ = Self.none
        sortLinked(p)
    }

    /// Simon Tatham's merge sort for linked lists, over the z links.
    mutating func sortLinked(_ head: Int) {
        var list = head
        var inSize = 1
        var numMerges: Int
        repeat {
            var p = list
            list = Self.none
            var tail = Self.none
            numMerges = 0

            while p != Self.none {
                numMerges += 1
                var q = p
                var pSize = 0
                for _ in 0..<inSize {
                    pSize += 1
                    q = nodes[q].nextZ
                    if q == Self.none { break }
                }
                var qSize = inSize

                while pSize > 0 || (qSize > 0 && q != Self.none) {
                    let e: Int
                    if pSize != 0 && (qSize == 0 || q == Self.none || nodes[p].z <= nodes[q].z) {
                        e = p
                        p = nodes[p].nextZ
                        pSize -= 1
                    } else {
                        e = q
                        q = nodes[q].nextZ
                        qSize -= 1
                    }
                    if tail != Self.none {
                        nodes[tail].nextZ = e
                    } else {
                        list = e
                    }
                    nodes[e].prevZ = tail
                    tail = e
                }
                p = q
            }
            nodes[tail].nextZ = Self.none
            inSize *= 2
        } while numMerges > 1
    }

    /// Interleaves the bits of the point's position on a 32768² grid. Clamping
    /// keeps the value monotonic in x and y even for points outside the outer
    /// ring's bounds, which the hashed ear test relies on.
    func zOrder(_ px: Double, _ py: Double) -> Int {
        var x = Int(max(0, min(32767, (px - minX) * invSize)))
        var y = Int(max(0, min(32767, (py - minY) * invSize)))
        x = (x | (x << 8)) & 0x00FF_00FF
        x = (x | (x << 4)) & 0x0F0F_0F0F
        x = (x | (x << 2)) & 0x3333_3333
        x = (x | (x << 1)) & 0x5555_5555
        y = (y | (y << 8)) & 0x00FF_00FF
        y = (y | (y << 4)) & 0x0F0F_0F0F
        y = (y | (y << 2)) & 0x3333_3333
        y = (y | (y << 1)) & 0x5555_5555
        return x | (y << 1)
    }

    // MARK: Predicates

    /// Earcut's triangle area: negative for counter-clockwise with Y up.
    func area(_ p: Node, _ q: Node, _ r: Node) -> Double {
        (q.y - p.y) * (r.x - q.x) - (q.x - p.x) * (r.y - q.y)
    }

    func area(_ p: Int, _ q: Int, _ r: Int) -> Double {
        area(nodes[p], nodes[q], nodes[r])
    }

    func equals(_ a: Int, _ b: Int) -> Bool {
        nodes[a].x == nodes[b].x && nodes[a].y == nodes[b].y
    }

    func pointInTriangle(_ ax: Double, _ ay: Double, _ bx: Double, _ by: Double, _ cx: Double, _ cy: Double, _ px: Double, _ py: Double) -> Bool {
        (cx - px) * (ay - py) >= (ax - px) * (cy - py)
            && (ax - px) * (by - py) >= (bx - px) * (ay - py)
            && (bx - px) * (cy - py) >= (cx - px) * (by - py)
    }

    /// Like `pointInTriangle`, but a point on the first corner doesn't count,
    /// so a hole bridged at that corner doesn't block the ear.
    func pointInTriangleExceptFirst(_ a: Node, _ b: Node, _ c: Node, _ p: Node) -> Bool {
        !(a.x == p.x && a.y == p.y) && pointInTriangle(a.x, a.y, b.x, b.y, c.x, c.y, p.x, p.y)
    }

    /// Whether a diagonal lies inside the polygon and crosses no edge.
    func isValidDiagonal(_ a: Int, _ b: Int) -> Bool {
        let nodeA = nodes[a], nodeB = nodes[b]
        guard nodes[nodeA.next].i != nodeB.i, nodes[nodeA.prev].i != nodeB.i, !intersectsPolygon(a, b) else { return false }
        // Locally visible, and not creating opposite-facing sectors.
        if locallyInside(a, b) && locallyInside(b, a) && middleInside(a, b)
            && (area(nodeA.prev, a, nodeB.prev) != 0 || area(a, nodeB.prev, b) != 0) {
            return true
        }
        // A zero-length diagonal between two convex corners at the same spot.
        return equals(a, b) && area(nodeA.prev, a, nodeA.next) > 0 && area(nodeB.prev, b, nodeB.next) > 0
    }

    func intersects(_ p1: Int, _ q1: Int, _ p2: Int, _ q2: Int) -> Bool {
        let o1 = sign(area(p1, q1, p2))
        let o2 = sign(area(p1, q1, q2))
        let o3 = sign(area(p2, q2, p1))
        let o4 = sign(area(p2, q2, q1))
        if o1 != o2 && o3 != o4 { return true }
        // Collinear cases: one end lies on the other segment.
        if o1 == 0 && onSegment(p1, p2, q1) { return true }
        if o2 == 0 && onSegment(p1, q2, q1) { return true }
        if o3 == 0 && onSegment(p2, p1, q2) { return true }
        if o4 == 0 && onSegment(p2, q1, q2) { return true }
        return false
    }

    /// For collinear points, whether `q` lies on segment `pr`.
    func onSegment(_ p: Int, _ q: Int, _ r: Int) -> Bool {
        let p = nodes[p], q = nodes[q], r = nodes[r]
        return q.x <= max(p.x, r.x) && q.x >= min(p.x, r.x) && q.y <= max(p.y, r.y) && q.y >= min(p.y, r.y)
    }

    func sign(_ value: Double) -> Int {
        value > 0 ? 1 : value < 0 ? -1 : 0
    }

    func intersectsPolygon(_ a: Int, _ b: Int) -> Bool {
        let ai = nodes[a].i, bi = nodes[b].i
        var p = a
        repeat {
            let node = nodes[p]
            let nextI = nodes[node.next].i
            if node.i != ai && nextI != ai && node.i != bi && nextI != bi && intersects(p, node.next, a, b) {
                return true
            }
            p = node.next
        } while p != a
        return false
    }

    /// Whether the diagonal from `a` toward `b` starts inside the polygon.
    func locallyInside(_ a: Int, _ b: Int) -> Bool {
        let node = nodes[a]
        return area(node.prev, a, node.next) < 0
            ? area(a, b, node.next) >= 0 && area(a, node.prev, b) >= 0
            : area(a, b, node.prev) < 0 || area(a, node.next, b) < 0
    }

    /// Whether the diagonal's midpoint is inside the polygon (even-odd rule).
    func middleInside(_ a: Int, _ b: Int) -> Bool {
        var p = a
        var inside = false
        let px = (nodes[a].x + nodes[b].x) / 2
        let py = (nodes[a].y + nodes[b].y) / 2
        repeat {
            let node = nodes[p], next = nodes[node.next]
            if (node.y > py) != (next.y > py) && next.y != node.y
                && px < (next.x - node.x) * (py - node.y) / (next.y - node.y) + node.x {
                inside.toggle()
            }
            p = node.next
        } while p != a
        return inside
    }

    // MARK: List editing

    /// Links `a` and `b` with a two-way bridge. Within one ring this splits it
    /// in two; between the outer ring and a hole it merges them. Returns the
    /// copy of `b` that starts the other side.
    mutating func splitPolygon(_ a: Int, _ b: Int) -> Int {
        let a2 = createNode(nodes[a].i, nodes[a].x, nodes[a].y)
        let b2 = createNode(nodes[b].i, nodes[b].x, nodes[b].y)
        let an = nodes[a].next
        let bp = nodes[b].prev

        nodes[a].next = b
        nodes[b].prev = a

        nodes[a2].next = an
        nodes[an].prev = a2

        nodes[b2].next = a2
        nodes[a2].prev = b2

        nodes[bp].next = b2
        nodes[b2].prev = bp

        return b2
    }

    mutating func createNode(_ i: Int, _ x: Double, _ y: Double) -> Int {
        nodes.append(Node(i: i, x: x, y: y))
        return nodes.count - 1
    }

    mutating func insertNode(_ i: Int, _ point: SIMD2<Double>, after last: Int?) -> Int {
        let p = createNode(i, point.x, point.y)
        if let last {
            let next = nodes[last].next
            nodes[p].next = next
            nodes[p].prev = last
            nodes[next].prev = p
            nodes[last].next = p
        } else {
            nodes[p].prev = p
            nodes[p].next = p
        }
        return p
    }

    /// Unlinks `p` from its neighbors. Its own links stay, so callers can still
    /// step from it to where it was.
    mutating func removeNode(_ p: Int) {
        let node = nodes[p]
        nodes[node.next].prev = node.prev
        nodes[node.prev].next = node.next
        if node.prevZ != Self.none { nodes[node.prevZ].nextZ = node.nextZ }
        if node.nextZ != Self.none { nodes[node.nextZ].prevZ = node.prevZ }
    }
}
