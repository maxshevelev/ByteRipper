import CoreGraphics
import Foundation

/// How the dump scrolls to a place a search or a difference step lands on:
/// not a jump, which loses the reader — where did the rows go, up or down? —
/// but a short glide that ends on the place.
///
/// A near place, within `honestReach` viewports, is scrolled to the whole way:
/// every row between passes by. A far one cannot be — a match a megabyte
/// away is thousands of screens — so the glide starts `approach` viewports
/// short of it, on the side it is reached from, and covers only that last
/// stretch: the reader sees the rows arrive from the direction the place lies
/// in, which is what the motion is for.
///
/// Pure: the hex view asks for a plan and for the position at a moment, and
/// drives the frames itself (`HexView.scrollVertically(to:)`).
///
/// Ease-out, near or far: the rows start at speed and slow to the place, so
/// the motion answers the key at once and the eye settles on where it ends.
struct ScrollGlide: Equatable {
    /// Where the motion visibly starts: the current position for a near
    /// place; `approach` viewports short of the target for a far one.
    let start: CGFloat
    let target: CGFloat
    let duration: TimeInterval

    /// Within this many viewports the scroll is shown whole.
    static let honestReach: CGFloat = 3
    /// How many viewports of a far way are shown.
    static let approach: CGFloat = 1.5
    /// The shortest and longest glides. Short enough that a key held through
    /// the matches is never kept waiting; long enough to be seen.
    static let shortestDuration: TimeInterval = 0.18
    static let longestDuration: TimeInterval = 0.32

    /// The glide from `origin` to `target`, both the clip view's vertical
    /// origin, in a viewport `viewport` points high. Nil when there is
    /// nothing to show: no distance, or no viewport.
    static func plan(from origin: CGFloat, to target: CGFloat, viewport: CGFloat) -> ScrollGlide? {
        let distance = abs(target - origin)
        guard distance > 0.5, viewport > 0 else { return nil }
        let screens = distance / viewport
        if screens <= honestReach {
            let duration = min(longestDuration, shortestDuration + 0.05 * Double(screens))
            return ScrollGlide(start: origin, target: target, duration: duration)
        }
        // From the side the target lies on: coming down to it, the rows rise
        // into place from below, so the glide starts above it.
        let direction: CGFloat = target > origin ? 1 : -1
        return ScrollGlide(start: target - direction * approach * viewport, target: target,
                           duration: longestDuration)
    }

    /// The position `elapsed` seconds in; the target once the glide is over.
    func position(after elapsed: TimeInterval) -> CGFloat {
        guard duration > 0 else { return target }
        let t = min(max(elapsed / duration, 0), 1)
        let eased = 1 - pow(1 - t, 3)
        return start + (target - start) * CGFloat(eased)
    }

    /// Whether `elapsed` seconds see the glide through.
    func isFinished(after elapsed: TimeInterval) -> Bool { elapsed >= duration }
}
