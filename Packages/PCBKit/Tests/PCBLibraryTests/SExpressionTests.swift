import Foundation
import Testing
@testable import PCBLibrary

struct SExpressionTests {
    @Test func parsesNestedListsAtomsAndStrings() throws {
        let expression = try SExpression.parse(#"(pad "1" smd (at -0.825 0) (size 0.8 0.95))"#)
        #expect(expression == .list([
            .atom("pad"), .string("1"), .atom("smd"),
            .list([.atom("at"), .atom("-0.825"), .atom("0")]),
            .list([.atom("size"), .atom("0.8"), .atom("0.95")]),
        ]))
    }

    @Test func numbersStayAtoms() throws {
        let expression = try SExpression.parse("(at 1.50 -2 1e3 abc)")
        #expect(expression.arguments.map(\.text) == ["1.50", "-2", "1e3", "abc"])
        #expect(expression.arguments.map(\.number) == [1.5, -2, 1000, nil])
        // A quoted number is a string, not a number.
        #expect(try SExpression.parse(#"("1")"#).elements.first?.number == nil)
    }

    @Test func resolvesEscapes() throws {
        let expression = try SExpression.parse(#"("a\"b" "c\\d" "e\nf" "tab\there" "C:\models\x.wrl" "")"#)
        #expect(expression.elements.map(\.text) == ["a\"b", "c\\d", "e\nf", "tab\there", #"C:\models\x.wrl"#, ""])
    }

    @Test func keepsUnicodeAndWhitespaceInStrings() throws {
        let expression = try SExpression.parse("(descr \"5 µm — 电阻\n second line\")")
        #expect(expression.arguments.first == .string("5 µm — 电阻\n second line"))
    }

    @Test func delimitersSplitAtoms() throws {
        let expression = try SExpression.parse("(a\"b\"c()\t\r\n)")
        #expect(expression == .list([.atom("a"), .string("b"), .atom("c"), .list([])]))
    }

    @Test func helpersFindChildren() throws {
        let pad = try SExpression.parse(#"(pad "" np_thru_hole circle (at 0 0) (drill oval 1 2) (layers "*.Cu" "*.Mask") (layers x))"#)
        #expect(pad.head == "pad")
        #expect(pad.arguments.first?.text == "")
        #expect(pad.child(named: "drill")?.hasFlag("oval") == true)
        #expect(pad.child(named: "at")?.hasFlag("oval") == false)
        #expect(pad.children(named: "layers").count == 2)
        #expect(pad.child(named: "size") == nil)
        #expect(SExpression.string("x").head == nil)
        #expect(SExpression.list([.string("x")]).head == nil)
    }

    @Test func errorsReportLineAndColumn() {
        func error(_ text: String) -> SExpressionParseError? {
            do {
                _ = try SExpression.parse(text)
                return nil
            } catch {
                return error
            }
        }
        #expect(error("") == SExpressionParseError(reason: .emptyInput, line: 1, column: 1))
        #expect(error("  \n ") == SExpressionParseError(reason: .emptyInput, line: 2, column: 2))
        #expect(error("(a (b c)") == SExpressionParseError(reason: .unclosedList, line: 1, column: 1))
        #expect(error("(a\n  (b c)\n  (d") == SExpressionParseError(reason: .unclosedList, line: 3, column: 3))
        #expect(error("(a))") == SExpressionParseError(reason: .unexpectedClosingParenthesis, line: 1, column: 4))
        #expect(error("(a\n \"bc)") == SExpressionParseError(reason: .unterminatedString, line: 2, column: 2))
        #expect(error(#"(a "bc\"#) == SExpressionParseError(reason: .unterminatedString, line: 1, column: 4))
        #expect(error("(a) b") == SExpressionParseError(reason: .trailingContent, line: 1, column: 5))
        #expect(error("(a) (b)") == SExpressionParseError(reason: .trailingContent, line: 1, column: 5))
        // Columns count characters, not UTF-8 bytes.
        #expect(error("(µ電 \"x") == SExpressionParseError(reason: .unterminatedString, line: 1, column: 5))
        #expect(error("(a\n  (b").map(String.init(describing:)) == "line 2, column 3: list opened here is never closed")
    }

    @Test func deepNestingDoesNotRecurse() throws {
        // The parser keeps its own stack, so even absurd nesting fails cleanly.
        let opens = String(repeating: "(", count: 200_000)
        #expect(throws: SExpressionParseError(reason: .unclosedList, line: 1, column: 200_000)) {
            try SExpression.parse(opens)
        }

        let depth = 1_000
        var expression = try SExpression.parse(String(repeating: "(a ", count: depth) + "x" + String(repeating: ")", count: depth))
        var levels = 0
        while case .list(let elements) = expression, elements.count == 2 {
            expression = elements[1]
            levels += 1
        }
        #expect(levels == depth)
        #expect(expression == .atom("x"))
    }

    @Test func parsesLargeInput() throws {
        let pad = #"(pad "1" smd roundrect (at -0.825 0) (size 0.8 0.95) (layers "F.Cu" "F.Mask" "F.Paste") (roundrect_rratio 0.25))"#
        let text = "(footprint \"Big\"\n" + String(repeating: "\t" + pad + "\n", count: 20_000) + ")"
        let expression = try SExpression.parse(text)
        #expect(expression.children(named: "pad").count == 20_000)
    }
}
