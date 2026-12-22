import Foundation

/// Ends the program when its main thread has been stuck for a long time, so that the Stream Deck app can start it again:
/// it notices a program that is gone, not one that stands still. Time asleep doesn't count. A program that was only
/// paused answers as soon as it goes on, so one late answer isn't enough: the same question must still be unanswered at
/// the next check.
public final class Watchdog: @unchecked Sendable {
    private let queue = DispatchQueue(label: "House Touch watchdog", qos: .utility)
    private let timer: DispatchSourceTimer
    /// When the question was asked that the main thread hasn't answered yet.
    private var asked: UInt64?
    private var wasLate = false

    public init(every: Double = 10, patience: Double = 60, now: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }, stuck: @escaping @Sendable () -> Void) {
        timer = DispatchSource.makeTimerSource(queue: queue)
        let timer = timer
        let next = { timer.schedule(deadline: .now() + every, leeway: .milliseconds(Int(every * 100))) }
        next()
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            // Counted from here, so two checks are never closer together, also after a pause.
            defer { next() }
            guard let asked = self.asked else {
                self.asked = now()
                return DispatchQueue.main.async { self.queue.async { (self.asked, self.wasLate) = (nil, false) } }
            }
            guard Double(now() - asked) / 1e9 > patience else { return }
            guard self.wasLate else { return self.wasLate = true }
            timer.cancel()
            stuck()
        }
        timer.resume()
    }

    public func stop() { timer.cancel() }
}
