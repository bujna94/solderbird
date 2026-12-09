import AppKit

extension BoardCanvasView: NSTextFieldDelegate {
    /// Focus moving elsewhere without Return drops a dimension's value;
    /// the Text tool's field adds what was typed, as Return does.
    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === textField {
            commitTextField()
        } else if field === dimensionField {
            cancelDimension()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        let isText = control === textField
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            if isText { commitTextField() } else { commitDimensionField() }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if isText {
                cancelTextField()
                return true
            }
            cancelDimension()
            takeFocus()
            return true
        default:
            return false
        }
    }
}
