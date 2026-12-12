import Foundation

@MainActor
final class SpacerFitter {
    struct Layout {
        let spacerFrame: CGRect
        let anchorFrame: CGRect
        let screenFrame: CGRect
        let auxiliaryTopRightArea: CGRect?
        var isOccluded = false

        var maximumLength: CGFloat {
            SpacerFitter.maximumSingleItemLength(
                anchorFrame: anchorFrame, screenFrame: screenFrame, auxiliaryTopRightArea: auxiliaryTopRightArea
            )
        }

        func accepts(_ length: CGFloat) -> Bool {
            SpacerFitter.isAccepted(
                spacerFrame: spacerFrame, toggleFrame: anchorFrame, requestedLength: length
            )
        }

        func acceptsRestored(_ length: CGFloat, anchorExpanded: Bool = false) -> Bool {
            guard length <= maximumLength else { return false }
            // An occluded outer spacer may keep its compact origin inside the newly widened inner spacer.
            let boundary = anchorExpanded ? anchorFrame.maxX : anchorFrame.minX
            return accepts(length) || (isOccluded && spacerFrame.width >= length && spacerFrame.minX < boundary)
        }
    }

    typealias ReadLayout = @MainActor () -> Layout?
    typealias SetLength = @MainActor (CGFloat) -> Void
    typealias ScheduleWork = @MainActor (Double, DispatchWorkItem) -> Void

    struct Stage {
        let readLayout: ReadLayout
        let setLength: SetLength
    }

    struct Relay {
        let overflow: Stage
        let spacer: Stage
        let prepare: @MainActor () -> Bool
        let onFailure: @MainActor () -> Void
    }

    nonisolated private static let alignmentTolerance: CGFloat = 12
    private let searchTolerance: CGFloat = 14
    private let scheduleWork: ScheduleWork
    private let layoutDelay = 0.08
    private var pendingWork: DispatchWorkItem?
    private var generation: UInt64 = 0
    private(set) var fittedLengths: (overflow: CGFloat, spacer: CGFloat)?

    init(scheduleWork: @escaping ScheduleWork = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }) {
        self.scheduleWork = scheduleWork
    }

    nonisolated static func isAccepted(
        spacerFrame: CGRect, toggleFrame: CGRect, requestedLength: CGFloat, anchorGap: CGFloat = 0
    ) -> Bool {
        // A spacer at the app menu boundary can push icons into overflow even when occluded.
        !spacerFrame.isEmpty && !toggleFrame.isEmpty
            && spacerFrame.minX < toggleFrame.minX && spacerFrame.width >= requestedLength
            && abs(spacerFrame.maxX - (toggleFrame.minX - anchorGap)) <= alignmentTolerance
    }

    nonisolated static func maximumSingleItemLength(
        anchorFrame: CGRect, screenFrame: CGRect, auxiliaryTopRightArea: CGRect?
    ) -> CGFloat {
        let leftBound = auxiliaryTopRightArea?.minX ?? screenFrame.minX
        let remaining = max(0, floor(anchorFrame.minX - leftBound))
        let halfScreenCap = max(0, floor(screenFrame.width * 0.45))
        return min(remaining, halfScreenCap)
    }

    func fit(_ relay: Relay) {
        cancel()
        fittedLengths = nil
        start(relay, currentLengths: nil, generation: generation)
    }

    func validateRestoredLengths(_ relay: Relay) {
        guard let lengths = fittedLengths else { return }
        cancel()
        let token = generation
        schedule(after: layoutDelay, generation: token) { fitter in
            guard relay.overflow.readLayout()?.acceptsRestored(lengths.overflow) == true,
                  lengths.spacer == 0 ||
                  relay.spacer.readLayout()?.acceptsRestored(lengths.spacer, anchorExpanded: true) == true else {
                fitter.fitRelay(relay, generation: token)
                return
            }
        }
    }

    func refit(_ relay: Relay, overflowLength: CGFloat, spacerLength: CGFloat) {
        cancel()
        let token = generation
        schedule(after: 0.15, generation: token) { fitter in
            fitter.start(relay, currentLengths: (overflowLength, spacerLength), generation: token)
        }
    }

    func cancel() {
        generation &+= 1
        pendingWork?.cancel()
        pendingWork = nil
    }

    private func start(
        _ relay: Relay, currentLengths: (overflow: CGFloat, spacer: CGFloat)?,
        retriesRemaining: Int = 4, generation token: UInt64
    ) {
        let ready = currentLengths != nil || relay.prepare()
        let layout = ready ? relay.overflow.readLayout() : nil
        guard generation == token else { return }
        guard let layout, !layout.anchorFrame.isEmpty, layout.maximumLength > 0 else {
            if retriesRemaining > 0 {
                schedule(after: 0.25, generation: token) { fitter in
                    fitter.start(
                        relay, currentLengths: currentLengths, retriesRemaining: retriesRemaining - 1, generation: token
                    )
                }
            } else {
                fittedLengths = nil
                relay.spacer.setLength(0)
                guard generation == token else { return }
                relay.overflow.setLength(0)
                relay.onFailure()
            }
            return
        }

        if let currentLengths, currentLengths.overflow > 0,
           currentLengths.overflow <= layout.maximumLength, layout.accepts(currentLengths.overflow) {
            let spacerLayout = currentLengths.spacer > 0 ? relay.spacer.readLayout() : nil
            guard generation == token else { return }
            let stage = currentLengths.spacer > 0 ? relay.spacer : relay.overflow
            let length = currentLengths.spacer > 0 ? currentLengths.spacer : currentLengths.overflow
            let activeLayout = currentLengths.spacer > 0 ? spacerLayout : layout
            if let activeLayout, activeLayout.acceptsRestored(length, anchorExpanded: currentLengths.spacer > 0) {
                let probeLength = min(activeLayout.maximumLength, length + 32)
                if probeLength > length {
                    probe(probeLength, stage: stage, generation: token) { fitter, accepted in
                        if accepted {
                            fitter.fitRelay(relay, generation: token)
                        } else {
                            stage.setLength(length)
                        }
                    }
                    return
                }
                // A full bar has no room to probe. Clearing it would briefly reveal every icon.
                if let fittedLengths, fittedLengths == currentLengths,
                   currentLengths.spacer > 0 || relay.spacer.readLayout()?.maximumLength == 0 {
                    return
                }
            }
        }
        fitRelay(relay, generation: token)
    }

    private func fitRelay(_ relay: Relay, generation token: UInt64) {
        fittedLengths = nil
        relay.spacer.setLength(0)
        guard generation == token else { return }
        relay.overflow.setLength(0)
        guard generation == token else { return }
        schedule(after: layoutDelay, generation: token) { fitter in
            guard let high = relay.overflow.readLayout()?.maximumLength, high > 0 else {
                relay.onFailure()
                return
            }
            fitter.fitStage(relay.overflow, high: high, generation: token) { fitter, length in
                guard length > 0 else {
                    relay.onFailure()
                    return
                }
                // The second stage needs the inner spacer's settled frame as its anchor.
                fitter.schedule(after: fitter.layoutDelay, generation: token) { fitter in
                    guard let layout = relay.spacer.readLayout() else {
                        relay.onFailure()
                        return
                    }
                    guard layout.maximumLength > fitter.searchTolerance else {
                        fitter.fittedLengths = (length, 0)
                        return
                    }
                    fitter.fitStage(relay.spacer, high: layout.maximumLength, generation: token) { fitter, outerLength in
                        // A single spacer can fill the whole available menu area.
                        // A misplaced outer item, however, cannot extend the first one.
                        if outerLength == 0 {
                            guard let outer = relay.spacer.readLayout(),
                                  outer.spacerFrame.isEmpty || outer.spacerFrame.minX <= outer.anchorFrame.minX else {
                                relay.onFailure()
                                return
                            }
                        }
                        fitter.fittedLengths = (length, outerLength)
                    }
                }
            }
        }
    }

    private func fitStage(
        _ stage: Stage, high: CGFloat, generation token: UInt64,
        completion: (@MainActor (SpacerFitter, CGFloat) -> Void)? = nil
    ) {
        guard generation == token, high > 0 else { return }
        probe(high, stage: stage, generation: token) { fitter, accepted in
            if accepted {
                completion?(fitter, high)
            } else {
                fitter.search(stage, high: high, restoreBeforeProbe: true, generation: token, completion: completion)
            }
        }
    }

    private func search(
        _ stage: Stage, low: CGFloat = 0, high: CGFloat, step: Int = 0,
        restoreBeforeProbe: Bool = false, generation token: UInt64,
        completion: (@MainActor (SpacerFitter, CGFloat) -> Void)?
    ) {
        // Zero is the safe fallback. Every subsequent lower bound has been accepted by FrontBoard.
        guard step < 9, high - low > searchTolerance else {
            if restoreBeforeProbe {
                stage.setLength(low)
            }
            guard generation == token else { return }
            completion?(self, low)
            return
        }
        if restoreBeforeProbe {
            // FrontBoard can reuse a rejected placement until the previous valid length has settled.
            stage.setLength(low)
            guard generation == token else { return }
            schedule(after: layoutDelay, generation: token) { fitter in
                fitter.search(stage, low: low, high: high, step: step, generation: token, completion: completion)
            }
            return
        }
        // A frozen origin can make a small increase appear to fit within the alignment tolerance.
        let length = max(low + Self.alignmentTolerance + 1, floor((low + high) / 2))
        probe(length, stage: stage, generation: token) { fitter, accepted in
            fitter.search(
                stage, low: accepted ? length : low, high: accepted ? high : length, step: step + 1,
                restoreBeforeProbe: !accepted, generation: token, completion: completion
            )
        }
    }

    private func probe(
        _ length: CGFloat, stage: Stage, generation token: UInt64,
        completion: @escaping @MainActor (SpacerFitter, Bool) -> Void
    ) {
        guard generation == token else { return }
        stage.setLength(length)
        guard generation == token else { return }
        schedule(after: layoutDelay, generation: token) { fitter in
            let accepted = stage.readLayout()?.accepts(length) ?? false
            guard fitter.generation == token else { return }
            completion(fitter, accepted)
        }
    }

    private func schedule(
        after delay: Double, generation token: UInt64, action: @escaping @MainActor (SpacerFitter) -> Void
    ) {
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == token, let pendingWork = self.pendingWork else { return }
                pendingWork.cancel()
                self.pendingWork = nil
                action(self)
            }
        }
        pendingWork = work
        scheduleWork(delay, work)
    }
}
