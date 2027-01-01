import SwiftUI
import UIKit

/// The app's touch feedback, named for what happened rather than how it feels,
/// so the same event feels the same everywhere.
@MainActor
enum Haptics {
    /// A value moved one step: a stepper, a preset.
    static func step() { UISelectionFeedbackGenerator().selectionChanged() }
    /// A value could not move further.
    static func limit() { UIImpactFeedbackGenerator(style: .rigid).impactOccurred() }
    /// Something small was switched or saved.
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    /// A command was sent to the grill.
    static func press() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    /// Something finished as asked: the grill took a setting, a timer started, a probe reached its target.
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    /// A step that cannot be undone is about to be offered.
    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
    /// Something did not work.
    static func failure() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
}

/// A quick side-to-side shake, for an entry that was refused. Animate `animatableData` up by one.
struct Shake: GeometryEffect {
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 9 * sin(animatableData * .pi * 6), y: 0))
    }
}
