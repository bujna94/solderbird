#if os(iOS)
import UIKit

/// A long press's menu that opens at the finger. Without it iOS lifts the
/// whole view the menu belongs to, the canvas, which shrinks the screen
/// while the menu is up; this lifts an invisible spot under the finger
/// instead, so the board stays put.
@MainActor
enum MenuAnchor {
    private static let tag = 0x4D454E55

    static func configuration(at location: CGPoint, menu: UIMenu) -> UIContextMenuConfiguration {
        UIContextMenuConfiguration(identifier: NSValue(cgPoint: location), previewProvider: nil) { _ in menu }
    }

    /// The spot to lift, for both showing and putting away the menu.
    static func preview(for configuration: UIContextMenuConfiguration, in view: UIView) -> UITargetedPreview? {
        guard let point = (configuration.identifier as? NSValue)?.cgPointValue else { return nil }
        let spot = view.viewWithTag(tag) ?? {
            let spot = UIView()
            spot.tag = tag
            spot.backgroundColor = .clear
            spot.isUserInteractionEnabled = false
            view.addSubview(spot)
            return spot
        }()
        spot.frame = CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(rect: spot.bounds)
        parameters.shadowPath = UIBezierPath()
        return UITargetedPreview(view: spot, parameters: parameters)
    }

    static func ended(in view: UIView, animator: (any UIContextMenuInteractionAnimating)?) {
        let remove: () -> Void = { [weak view] in view?.viewWithTag(tag)?.removeFromSuperview() }
        if let animator { animator.addCompletion(remove) } else { remove() }
    }
}
#endif
