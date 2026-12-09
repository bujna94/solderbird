/// Orders strings the way people count: "R2" before "R10".
public func naturalOrder(_ a: String, _ b: String) -> Bool {
    switch naturalComparison(a, b) {
    case .orderedAscending: true
    case .orderedDescending: false
    case .orderedSame: a < b
    }
}

/// Compares runs of digits by their value and everything else ignoring case,
/// like Foundation's `compare(_:options: [.numeric, .caseInsensitive])`
/// (which the browser build doesn't have).
public func naturalComparison(_ a: String, _ b: String) -> ComparisonResult {
    let a = Array(a.lowercased().unicodeScalars), b = Array(b.lowercased().unicodeScalars)
    func isDigit(_ scalar: Unicode.Scalar) -> Bool { ("0"..."9").contains(scalar) }
    func digitRun(_ scalars: [Unicode.Scalar], from start: Int) -> (digits: ArraySlice<Unicode.Scalar>, end: Int) {
        var end = start
        while end < scalars.count && isDigit(scalars[end]) { end += 1 }
        var first = start
        while first < end - 1 && scalars[first] == "0" { first += 1 }
        return (scalars[first..<end], end)
    }
    var i = 0, j = 0
    while i < a.count && j < b.count {
        if isDigit(a[i]) && isDigit(b[j]) {
            let left = digitRun(a, from: i), right = digitRun(b, from: j)
            if left.digits.count != right.digits.count {
                return left.digits.count < right.digits.count ? .orderedAscending : .orderedDescending
            }
            for (x, y) in zip(left.digits, right.digits) where x != y {
                return x < y ? .orderedAscending : .orderedDescending
            }
            i = left.end
            j = right.end
        } else {
            if a[i] != b[j] { return a[i] < b[j] ? .orderedAscending : .orderedDescending }
            i += 1
            j += 1
        }
    }
    if i < a.count { return .orderedDescending }
    if j < b.count { return .orderedAscending }
    return .orderedSame
}
