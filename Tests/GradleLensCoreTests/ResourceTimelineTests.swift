import Darwin
import Foundation
import Testing
@testable import GradleLensCore

@Suite struct ResourceTimelineTests {
    private static func makeRun(startedAt: Date = Date(timeIntervalSince1970: 1_700_000_000), duration: TimeInterval) -> BuildRecord {
        BuildRecord(
            projectID: "proj",
            startedAt: startedAt,
            duration: duration,
            outcome: .succeeded,
            requestedTasks: ["build"]
        )
    }

    @Test func controlledLiveWorkloadReportsProcessAndMachineMetricsWithLowOverhead() async {
        let sampler = ResourceSampler()
        let pid = getpid()

        let samplingTask = Task {
            await sampler.sample(pid: pid, interval: 0.1, duration: 0.45, scope: .trackedProcess)
        }

        // Controlled 16 MB allocation (touch every page) + CPU burst (~280ms)
        let burstResult = await Task.detached(priority: .userInitiated) { () -> Double in
            let byteCount = 16 * 1024 * 1024
            var buffer = [UInt8](repeating: 0, count: byteCount)
            for idx in stride(from: 0, to: byteCount, by: 4096) {
                buffer[idx] = UInt8(idx & 0xFF)
            }
            let deadline = ContinuousClock().now.advanced(by: .milliseconds(280))
            var acc = Double(buffer[0])
            var x = 1.0001
            while ContinuousClock().now < deadline {
                for i in 1...10_000 {
                    x = (x * 1.000001).squareRoot() + Double(i % 7) * 0.0001
                }
                acc += x
            }
            return acc + Double(buffer[byteCount - 4096])
        }.value

        let result = await samplingTask.value
        #expect(burstResult.isFinite)
        #expect(result.process.count >= 2)
        #expect(result.machine.count >= 2)
        #expect(result.process.contains { ($0.residentMemoryBytes ?? 0) > 0 })
        #expect(result.process.contains { ($0.cpuPercent ?? 0) > 0 })
        #expect(result.process.allSatisfy { $0.gcTimeSeconds == nil })
        #expect(result.machine.contains { $0.thermalState != .unknown })
        #expect(result.machine.contains { ($0.memoryTotalBytes ?? 0) > 0 })
        #expect(result.selfOverheadPerSampleMs >= 0)
        #expect(result.selfOverheadPerSampleMs < 10.0, "Measured overhead: \(result.selfOverheadPerSampleMs) ms/sample")
    }

    @Test func appClosedMissingSamplesProducesFullRunGapWithoutFabricatingZeroes() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let run = Self.makeRun(startedAt: start, duration: 10.0)

        let timeline = ResourceTimeline.align(
            to: run,
            processSamples: [],
            machineSamples: [],
            samplingInterval: 0.5
        )

        #expect(timeline.processScope == nil)
        #expect(timeline.processSamples.isEmpty)
        #expect(timeline.machineSamples.isEmpty)
        #expect(timeline.isAppClosedMissing)
        #expect(timeline.gaps.count == 1)
        #expect(timeline.gaps[0].reason == .appClosed)
        #expect(timeline.gaps[0].startOffset == 0)
        #expect(timeline.gaps[0].endOffset == 10.0)
        #expect(timeline.gaps[0].duration == 10.0)

        #expect(timeline.coverage.cpu == .missing)
        #expect(timeline.coverage.memory == .missing)
        #expect(timeline.coverage.gcTime == .missing)
        #expect(timeline.coverage.diskActivity == .missing)
        #expect(timeline.coverage.networkActivity == .missing)
        #expect(timeline.coverage.memoryPressure == .missing)
        #expect(timeline.coverage.thermalState == .missing)

        #expect(timeline.peakProcessCPUPercent == nil)
        #expect(timeline.peakProcessMemoryBytes == nil)
        #expect(timeline.peakThermalState == .unknown)
        #expect(timeline.peakMemoryPressure == .unknown)
    }

    @Test func midRunSamplingGapDetectionPreservesValidSamples() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let run = Self.makeRun(startedAt: start, duration: 6.0)
        let offsets: [TimeInterval] = [0.0, 0.5, 1.0, 5.0, 5.5]

        let processSamples = offsets.enumerated().map { idx, offset in
            ProcessResourceSample(
                timestamp: start.addingTimeInterval(offset),
                pid: 4242,
                scope: .gradleDaemon,
                cpuPercent: idx == 0 ? nil : Double(idx) * 20.0,
                residentMemoryBytes: UInt64(512_000_000 + idx * 10_000_000)
            )
        }

        let timeline = ResourceTimeline.align(
            to: run,
            processSamples: processSamples,
            machineSamples: [],
            samplingInterval: 0.5
        )

        #expect(timeline.processSamples.count == 5)
        #expect(timeline.processScope == .gradleDaemon)
        #expect(timeline.gaps.count == 1)
        #expect(timeline.gaps[0].reason == .samplingGap)
        #expect(timeline.gaps[0].startOffset == 1.0)
        #expect(timeline.gaps[0].endOffset == 5.0)
        #expect(timeline.gaps[0].duration == 4.0)
    }

    @Test func daemonAndMachineSeparationAndPerMetricCoverage() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let run = Self.makeRun(startedAt: start, duration: 2.0)

        let daemonSamples: [ProcessResourceSample] = [
            ProcessResourceSample(
                timestamp: start.addingTimeInterval(0.0),
                pid: 9001,
                scope: .gradleDaemon,
                cpuPercent: nil,
                residentMemoryBytes: 1_000_000_000,
                gcTimeSeconds: 0.12,
                diskReadBytes: 4_096,
                diskWriteBytes: 8_192
            ),
            ProcessResourceSample(
                timestamp: start.addingTimeInterval(1.0),
                pid: 9001,
                scope: .gradleDaemon,
                cpuPercent: 145.0,
                residentMemoryBytes: 1_250_000_000,
                gcTimeSeconds: 0.35,
                diskReadBytes: 20_480,
                diskWriteBytes: 40_960
            ),
            // Mis-scoped entry must be excluded from process-scoped samples
            ProcessResourceSample(
                timestamp: start.addingTimeInterval(1.5),
                pid: 0,
                scope: .machineWide,
                cpuPercent: 999.0,
                residentMemoryBytes: 9_999_999_999
            ),
            // Out-of-window sample must be excluded
            ProcessResourceSample(
                timestamp: start.addingTimeInterval(5.0),
                pid: 9001,
                scope: .gradleDaemon,
                cpuPercent: 300.0,
                residentMemoryBytes: 5_000_000_000
            ),
        ]

        let machineSamples: [MachineResourceSample] = [
            MachineResourceSample(
                timestamp: start.addingTimeInterval(0.0),
                cpuPercent: nil,
                memoryUsedBytes: 12_000_000_000,
                memoryTotalBytes: 32_000_000_000,
                memoryPressure: .normal,
                thermalState: .nominal,
                networkRxBytesPerSec: nil,
                networkTxBytesPerSec: nil
            ),
            MachineResourceSample(
                timestamp: start.addingTimeInterval(1.0),
                cpuPercent: 62.5,
                memoryUsedBytes: 20_000_000_000,
                memoryTotalBytes: 32_000_000_000,
                memoryPressure: .warning,
                thermalState: .serious,
                networkRxBytesPerSec: 1_048_576,
                networkTxBytesPerSec: 262_144
            ),
        ]

        let fullTimeline = ResourceTimeline.align(
            to: run,
            processSamples: daemonSamples,
            machineSamples: machineSamples,
            samplingInterval: 1.0
        )

        #expect(fullTimeline.processScope == .gradleDaemon)
        #expect(fullTimeline.processSamples.count == 2)
        #expect(fullTimeline.machineSamples.count == 2)
        #expect(fullTimeline.peakProcessCPUPercent == 145.0)
        #expect(fullTimeline.peakProcessMemoryBytes == 1_250_000_000)
        #expect(fullTimeline.peakProcessGCTimeSeconds == 0.35)
        #expect(fullTimeline.processDiskReadDeltaBytes == 16_384)
        #expect(fullTimeline.processDiskWriteDeltaBytes == 32_768)
        #expect(fullTimeline.peakMachineCPUPercent == 62.5)
        #expect(fullTimeline.peakMemoryPressure == .warning)
        #expect(fullTimeline.peakThermalState == .serious)
        #expect(fullTimeline.peakNetworkRxBytesPerSec == 1_048_576)
        #expect(fullTimeline.peakNetworkTxBytesPerSec == 262_144)

        #expect(fullTimeline.coverage.cpu == .observed)
        #expect(fullTimeline.coverage.memory == .observed)
        #expect(fullTimeline.coverage.gcTime == .observed)
        #expect(fullTimeline.coverage.diskActivity == .observed)
        #expect(fullTimeline.coverage.networkActivity == .observed)
        #expect(fullTimeline.coverage.memoryPressure == .observed)
        #expect(fullTimeline.coverage.thermalState == .observed)
        #expect(fullTimeline.coverage.observedCount == 7)

        // Partial coverage check: GC, disk, network, pressure, and thermal remain missing when unobserved
        let partialTimeline = ResourceTimeline.align(
            to: run,
            processSamples: [
                ProcessResourceSample(
                    timestamp: start.addingTimeInterval(0.5),
                    pid: 9001,
                    scope: .gradleDaemon,
                    cpuPercent: 40.0,
                    residentMemoryBytes: 500_000_000
                )
            ],
            machineSamples: [
                MachineResourceSample(
                    timestamp: start.addingTimeInterval(0.5),
                    memoryPressure: .unknown,
                    thermalState: .unknown
                )
            ],
            samplingInterval: 1.0
        )

        #expect(partialTimeline.coverage.cpu == .observed)
        #expect(partialTimeline.coverage.memory == .observed)
        #expect(partialTimeline.coverage.gcTime == .missing)
        #expect(partialTimeline.coverage.diskActivity == .missing)
        #expect(partialTimeline.coverage.networkActivity == .missing)
        #expect(partialTimeline.coverage.memoryPressure == .missing)
        #expect(partialTimeline.coverage.thermalState == .missing)
        #expect(partialTimeline.coverage.observedCount == 2)
    }

    @Test func machineOnlySamplesMarkProcessUnavailableAndRoundTripCodable() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let run = Self.makeRun(startedAt: start, duration: 2.0)
        let machineOnly = [
            MachineResourceSample(
                timestamp: start.addingTimeInterval(0.5),
                memoryUsedBytes: 8_000_000_000,
                memoryTotalBytes: 16_000_000_000,
                memoryPressure: .normal,
                thermalState: .fair
            )
        ]

        let timeline = ResourceTimeline.align(
            to: run,
            processSamples: [],
            machineSamples: machineOnly,
            samplingInterval: 1.0
        )

        #expect(timeline.isProcessUnavailable)
        #expect(timeline.processScope == nil)
        #expect(timeline.gaps.contains { $0.reason == .processUnavailable })

        let encoded = try JSONEncoder().encode(timeline)
        let decoded = try JSONDecoder().decode(ResourceTimeline.self, from: encoded)
        #expect(decoded == timeline)
    }
}
