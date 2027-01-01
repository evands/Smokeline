import ActivityKit
import Foundation
import GrillKit

/// Starts the cook's Live Activity, keeps it current while the app is open,
/// and passes its push tokens to the relay, which keeps it current otherwise.
@MainActor
final class LiveActivityManager {
    static let shared = LiveActivityManager()

    private var observed: Set<String> = []
    private var lastShown: CookContentState?
    private let defaults = UserDefaults.standard

    /// The cook (by start time) whose activity the user swiped away; it is not restarted.
    private var dismissedCook: Int {
        get { defaults.integer(forKey: "dismissedCook") }
        set { defaults.set(newValue, forKey: "dismissedCook") }
    }

    var isRunning: Bool { !Activity<CookActivityAttributes>.activities.isEmpty }
    var isAllowed: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    /// Begins listening for tokens. Call once at launch, including a launch in
    /// the background after the relay started an activity by push.
    func startObserving() {
        Task {
            for await token in Activity<CookActivityAttributes>.pushToStartTokenUpdates {
                AppModel.shared.didReceive(pushToStartToken: token.hex)
            }
        }
        Task {
            for await activity in Activity<CookActivityAttributes>.activityUpdates {
                observe(activity)
            }
        }
        Activity<CookActivityAttributes>.activities.forEach(observe)
    }

    private func observe(_ activity: Activity<CookActivityAttributes>) {
        guard observed.insert(activity.id).inserted else { return }
        Task {
            for await token in activity.pushTokenUpdates {
                AppModel.shared.didReceive(activityToken: token.hex)
            }
        }
        Task {
            for await state in activity.activityStateUpdates {
                if state == .dismissed {
                    dismissedCook = activity.attributes.startedAt
                }
                if state == .dismissed || state == .ended {
                    AppModel.shared.activityEnded()
                }
            }
        }
    }

    /// Brings the activity in line with a fresh reading.
    func sync(with state: RelayState, settings: AppModel.Settings, viaRelay: Bool) {
        let activities = Activity<CookActivityAttributes>.activities
        guard let started = state.cookStarted else {
            if !activities.isEmpty { end(with: state.live) }
            return
        }
        if activities.isEmpty {
            if settings.autoStartActivity, dismissedCook != started {
                start(state: state, celsius: settings.celsius, viaRelay: viaRelay)
            }
            return
        }
        // Compare without the timestamp, which changes on every reading.
        var comparable = state.live
        comparable.updated = 0
        guard comparable != lastShown else { return }
        lastShown = comparable
        let content = ActivityContent(state: state.live, staleDate: Date().addingTimeInterval(15 * 60))
        for activity in activities {
            Task { await activity.update(content) }
        }
    }

    /// Starts the activity for the cook in progress. Returns a reason when it cannot.
    @discardableResult
    func start(state: RelayState, celsius: Bool, viaRelay: Bool) -> String? {
        guard let started = state.cookStarted else { return "The grill is off." }
        guard isAllowed else { return "Live Activities are turned off for Smokeline in Settings." }
        guard !isRunning else { return nil }
        dismissedCook = 0
        let attributes = CookActivityAttributes(grillName: state.grillName, startedAt: started, celsius: celsius)
        let content = ActivityContent(state: state.live, staleDate: Date().addingTimeInterval(15 * 60))
        do {
            // Without the relay nothing can push to it; it then updates only while the app is open.
            let activity = try Activity.request(attributes: attributes, content: content,
                                                pushType: viaRelay ? .token : nil)
            observe(activity)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func end(with state: CookContentState? = nil) {
        lastShown = nil
        for activity in Activity<CookActivityAttributes>.activities {
            let final = state.map { ActivityContent(state: $0, staleDate: nil) }
            Task { await activity.end(final, dismissalPolicy: .after(Date().addingTimeInterval(15 * 60))) }
        }
    }

    /// Ends the activity because the user asked, and leaves it off for this cook.
    func stop(cookStarted: Int?) {
        dismissedCook = cookStarted ?? 0
        lastShown = nil
        for activity in Activity<CookActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
