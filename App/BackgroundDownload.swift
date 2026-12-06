import BackgroundTasks
import Foundation
import UIKit

/// Background time for a download run, as the sync coordinator sees it. The device asks iOS
/// (`BackgroundDownload`); a test hands out claims that never expire unless the test says so.
@MainActor
protocol BackgroundTime: AnyObject, Sendable {
    /// Ask for time for a run that is about to start. `onExpire` cancels the run; whatever did
    /// not land stays queued.
    func begin(title: String, total: Int, onExpire: @escaping @MainActor () -> Void) -> any BackgroundTimeClaim
}

/// One run's claim on background time: `update` feeds the system progress, `finish` gives the
/// time back.
@MainActor
protocol BackgroundTimeClaim: AnyObject, Sendable {
    func update(done: Int, total: Int)
    func finish(success: Bool)
}

/// A download keeps going after the app is left.
///
/// Two mechanisms, the better one first:
/// 1. iOS 26 and later: a continued-processing task (`BGContinuedProcessingTask`). It is asked
///    for while the user is still looking at the app, iOS shows its progress in a system Live
///    Activity, and the app keeps running in the background until the run ends or iOS needs the
///    room back.
/// 2. Before that, or when iOS turns the request down: the half minute a task that is finishing
///    up gets (`beginBackgroundTask`).
///
/// Either way, when time runs out the run is cancelled where it stands. Nothing is lost: the
/// queue is the set of LocalCopies still `queued`, and the sync coordinator resumes it the next
/// time the app comes to the front or the network comes back. Nothing here talks to the server
/// itself.
@MainActor
final class BackgroundDownload: BackgroundTime {
    /// Listed with the `.*` wildcard in `BGTaskSchedulerPermittedIdentifiers`; every run submits
    /// a fresh suffix, because iOS kills an app that registers one identifier twice.
    static var identifierPrefix: String {
        "\(Bundle.main.bundleIdentifier ?? "com.dacbreakpoint.fastculli").download"
    }

    /// One download run's claim on background time. `update` feeds the system progress UI;
    /// `finish` gives the time back.
    @MainActor
    final class Claim: BackgroundTimeClaim {
        fileprivate var finishingUp: UIBackgroundTaskIdentifier = .invalid
        fileprivate var continued: AnyObject?
        fileprivate var latest: (done: Int, total: Int) = (0, 0)
        fileprivate var ended = false

        func update(done: Int, total: Int) {
            latest = (done, total)
            if #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask {
                Self.apply(latest, to: task)
            }
        }

        @available(iOS 26.0, *)
        fileprivate static func apply(_ counts: (done: Int, total: Int), to task: BGContinuedProcessingTask) {
            task.progress.totalUnitCount = Int64(max(counts.total, 1))
            task.progress.completedUnitCount = Int64(min(counts.done, max(counts.total, 1)))
            task.updateTitle(
                "Downloading previews",
                subtitle: "\(counts.done) of \(counts.total) · continues where it stopped"
            )
        }

        func finish(success: Bool) {
            guard !ended else { return }
            ended = true
            if #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask {
                task.setTaskCompleted(success: success)
            }
            continued = nil
            if finishingUp != .invalid {
                UIApplication.shared.endBackgroundTask(finishingUp)
                finishingUp = .invalid
            }
        }
    }

    func begin(title: String, total: Int, onExpire: @escaping @MainActor () -> Void) -> any BackgroundTimeClaim {
        let claim = Claim()
        claim.latest = (0, total)

        claim.finishingUp = UIApplication.shared.beginBackgroundTask(withName: "FastCulli download") { [weak claim] in
            MainActor.assumeIsolated {
                guard let claim else { return }
                // The half minute is up, and iOS wants it back now whatever else is running.
                if claim.finishingUp != .invalid {
                    UIApplication.shared.endBackgroundTask(claim.finishingUp)
                    claim.finishingUp = .invalid
                }
                // A continued-processing task carries the run on; without one it stops here.
                guard claim.continued == nil else { return }
                onExpire()
                claim.finish(success: false)
            }
        }

        if #available(iOS 26.0, *) {
            submitContinued(claim, title: title, onExpire: onExpire)
        }
        return claim
    }

    @available(iOS 26.0, *)
    private func submitContinued(_ claim: Claim, title: String, onExpire: @escaping @MainActor () -> Void) {
        let identifier = "\(Self.identifierPrefix).\(UUID().uuidString)"
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                // The run may have ended before iOS got round to starting the task.
                guard !claim.ended else {
                    task.setTaskCompleted(success: true)
                    return
                }
                claim.continued = task
                Claim.apply(claim.latest, to: task)
                task.expirationHandler = {
                    Task { @MainActor in
                        onExpire()
                        claim.finish(success: false)
                    }
                }
            }
        }
        guard registered else { return }

        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier,
            title: "Downloading previews",
            subtitle: title
        )
        // Now or not at all: a request iOS queues for later would start after the run is over.
        request.strategy = .fail
        // Turned down (Low Power Mode, too many running): the half minute is still there.
        try? BGTaskScheduler.shared.submit(request)
    }
}
