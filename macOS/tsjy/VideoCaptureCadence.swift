import Foundation

/// Pace from the media timeline, not from the jitter of capture callbacks.
struct VideoCaptureCadence {
    private var nextPresentationTime: TimeInterval?
    private var previousTime: TimeInterval?
    private var previousFPS: Int?

    mutating func shouldEmit(at time: TimeInterval, framesPerSecond: Int) -> Bool {
        guard time.isFinite else { return false }
        let fps = max(1, framesPerSecond)
        let interval = 1 / Double(fps)
        if previousFPS != fps || previousTime.map({ time < $0 }) == true {
            nextPresentationTime = nil
        }
        previousTime = time
        previousFPS = fps
        guard let next = nextPresentationTime else {
            nextPresentationTime = time + interval
            return true
        }
        guard time + interval * 0.1 >= next else { return false }
        let elapsedIntervals = max(1, floor((time - next) / interval) + 1)
        nextPresentationTime = next + elapsedIntervals * interval
        return true
    }
}
