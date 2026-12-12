import Foundation

@MainActor
final class AutoCollapseScheduler {
    typealias ScheduleWork = @MainActor (Double, DispatchWorkItem) -> Void

    private let scheduleWork: ScheduleWork
    private var pendingWork: DispatchWorkItem?
    private var generation: UInt64 = 0

    init(scheduleWork: @escaping ScheduleWork = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }) {
        self.scheduleWork = scheduleWork
    }

    func schedule(after seconds: Double, action: @escaping @MainActor () -> Void) {
        cancel()
        let scheduledGeneration = generation
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == scheduledGeneration, self.pendingWork != nil else { return }
                self.pendingWork = nil
                action()
            }
        }
        pendingWork = work
        scheduleWork(seconds, work)
    }

    func cancel() {
        generation &+= 1
        pendingWork?.cancel()
        pendingWork = nil
    }
}
