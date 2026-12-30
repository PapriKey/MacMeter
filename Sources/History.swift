import Foundation

enum Metric: Hashable {
    case gpuPower, gpuUsed, gpuAllocated
    case cpu, cluster(String), gpu, renderer, tiler, memory, temperature, fan(Int), down, up, read, write, system, chip
}

struct History {
    struct Sample {
        let time: TimeInterval
        let interval: Double
        var values: [Metric: Double]
    }

    static let periods = [1, 5, 10, 15]
    private(set) var samples: [Sample] = []

    mutating func record(_ sample: Sample) {
        if let last = samples.last {
            if sample.time < last.time { samples.removeAll() }
            else if sample.time - last.time < 0.5 { return }
        }
        let earliest = sample.time - Double(Self.periods.max()! * 60)
        if let first = samples.first, first.time < earliest {
            samples.removeFirst(samples.prefix { $0.time < earliest }.count)
        }
        samples.append(sample)
    }

    func window(minutes: Int) -> ArraySlice<Sample> {
        let start = (samples.last?.time ?? 0) - Double(minutes * 60)
        return samples.drop { $0.time < start }
    }
}
