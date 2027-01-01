import ActivityKit
import GrillKit

/// The Live Activity for a cook.
///
/// The relay starts and updates this by push, so the type's name and the JSON
/// shape of its fields are part of the protocol: the name is sent as
/// `attributes-type`, and the fields must encode like `GrillKit.CookAttributes`.
struct CookActivityAttributes: ActivityAttributes {
    typealias ContentState = CookContentState

    var grillName: String
    /// When the grill was turned on, Unix seconds.
    var startedAt: Int
    var celsius: Bool
}
