import Foundation

/// Wall-clock intervals between successful Metal completions, with GPU timestamps when available.
struct FrameBenchmark {
    private var firstCompletion: Double?
    private var start: Double?
    private var previous: Double?
    private var intervals: [Double] = []
    private var gpuTimes: [Double] = []
    private var finished = false

    mutating func record(at now: Double, gpuSeconds: Double) -> String? {
        guard !finished else { return nil }
        guard let firstCompletion else {
            self.firstCompletion = now
            return nil
        }
        guard now - firstCompletion >= 3 else { return nil }
        defer { previous = now }
        guard let previous, let start else {
            self.start = now
            return nil
        }
        intervals.append(now - previous)
        if gpuSeconds > 0 { gpuTimes.append(gpuSeconds) }
        let duration = now - start
        guard duration >= 20 else { return nil }
        finished = true
        let sorted = intervals.sorted()
        let p95 = sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1] * 1000
        var result = String(format: "%d intervals, %.2f s, %.2f FPS, p95 %.1f ms",
                            intervals.count, duration, Double(intervals.count) / duration, p95)
        if gpuTimes.count == intervals.count {
            result += String(format: ", mean GPU %.1f ms", 1000 * gpuTimes.reduce(0, +) / Double(gpuTimes.count))
        }
        return result
    }
}
