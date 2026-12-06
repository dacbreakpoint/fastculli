import BackgroundTasks
import Foundation
import UIKit

/// Hearts leave the phone while it is in your pocket, not the next time you open the app.
///
/// Two mechanisms, because iOS gives no single one that is both prompt and sure:
/// 1. Going to the background with changes pending, the app asks for the half minute iOS grants
///    a task that is finishing up (`beginBackgroundTask`) and pushes right away. Over a home
///    network or a VPN that is plenty for a push and its re-read.
/// 2. It also books an app-refresh task (`BGAppRefreshTask`) for later, so a push that did not
///    get its half minute, or found the server silent, is tried again when iOS next wakes the
///    app. iOS decides when; the request is only a wish.
///
/// Both paths run the same `PushCoordinator.push(auto:)`, with the same guard and the same
/// rules. Nothing here talks to the server itself.
@MainActor
final class BackgroundPush {
    static var taskIdentifier: String {
        "\(Bundle.main.bundleIdentifier ?? "com.dacbreakpoint.fastculli").push"
    }

    private unowned let environment: AppEnvironment
    private var finishingUp: UIBackgroundTaskIdentifier = .invalid
    private var registered = false

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    /// Once, before the app finishes launching, or iOS refuses to run the refresh task.
    func register() {
        guard !registered else { return }
        registered = true
        // The handler is main-actor code (this class is @MainActor), so iOS must call it on the
        // main queue. With `using: nil` it runs on a background queue and Swift 6 traps.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskIdentifier, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let refresh = task as? BGAppRefreshTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                Task { @MainActor in
                    await self?.handle(refresh)
                }
            }
        }
    }

    /// Trigger: the app went to the background. Push now if anything is pending, and book a
    /// refresh for later either way.
    func appDidEnterBackground() {
        guard environment.isConfigured else { return }
        scheduleRefresh()
        Task { await pushWhileFinishingUp() }
    }

    // MARK: - The half minute

    private func pushWhileFinishingUp() async {
        await environment.pushCoordinator.refresh()
        guard environment.pushCoordinator.pendingCount > 0, finishingUp == .invalid else { return }

        finishingUp = UIApplication.shared.beginBackgroundTask(withName: "FastCulli push") { [weak self] in
            // Time is up. The push itself is safe to cut: nothing is written down until the
            // server has answered and been re-read, so what did not finish stays pending.
            self?.endFinishingUp()
        }
        guard finishingUp != .invalid else { return }
        await environment.repository.log(.info, "Pushing in the background before the app sleeps")
        await environment.pushCoordinator.push(auto: true)
        endFinishingUp()
    }

    private func endFinishingUp() {
        guard finishingUp != .invalid else { return }
        UIApplication.shared.endBackgroundTask(finishingUp)
        finishingUp = .invalid
    }

    // MARK: - The refresh task

    private func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: Self.taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        // A refusal (the simulator, Low Power Mode, background refresh off) is not an error the
        // user can act on here; the next foreground pushes anyway.
        try? BGTaskScheduler.shared.submit(request)
    }

    private func handle(_ task: BGAppRefreshTask) async {
        let work = Task { @MainActor in
            await environment.pushCoordinator.refresh()
            if environment.pushCoordinator.pendingCount > 0 {
                await environment.repository.log(.info, "Pushing from a background refresh")
                await environment.pushCoordinator.push(auto: true)
            }
        }
        task.expirationHandler = { work.cancel() }
        await work.value
        task.setTaskCompleted(success: !work.isCancelled)
        // Still something pending, or new hearts since: ask for another turn.
        if environment.pushCoordinator.pendingCount > 0 { scheduleRefresh() }
    }
}
