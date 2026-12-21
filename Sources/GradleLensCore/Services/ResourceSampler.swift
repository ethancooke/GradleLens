import Darwin
import Foundation

public actor ResourceSampler {
    private struct ProcessBaseline: Sendable {
        let pid: Int32
        let cpuTicks: UInt64
        let timestamp: Date
    }

    private struct MachineCPUBaseline: Sendable {
        let active: UInt64
        let total: UInt64
    }

    private struct NetworkBaseline: Sendable {
        let rxBytes: UInt64
        let txBytes: UInt64
        let timestamp: Date
    }

    private let timebaseNumer: UInt64
    private let timebaseDenom: UInt64
    private var processBaseline: ProcessBaseline?
    private var machineCPUBaseline: MachineCPUBaseline?
    private var networkBaseline: NetworkBaseline?

    public init() {
        var info = mach_timebase_info_data_t()
        if mach_timebase_info(&info) == KERN_SUCCESS, info.denom > 0 {
            self.timebaseNumer = UInt64(info.numer)
            self.timebaseDenom = UInt64(info.denom)
        } else {
            self.timebaseNumer = 1
            self.timebaseDenom = 1
        }
    }

    public func reset() {
        processBaseline = nil
        machineCPUBaseline = nil
        networkBaseline = nil
    }

    public func sampleOnce(
        pid: Int32?,
        scope: ResourceProcessScope = .trackedProcess
    ) -> (process: ProcessResourceSample?, machine: MachineResourceSample) {
        let now = Date()
        let effectiveScope: ResourceProcessScope = scope.isProcessScoped ? scope : .trackedProcess
        let process = pid.flatMap { sampleProcess(pid: $0, scope: effectiveScope, at: now) }
        let machine = sampleMachine(at: now)
        return (process, machine)
    }

    public func sample(
        pid: Int32?,
        interval: TimeInterval,
        duration: TimeInterval,
        scope: ResourceProcessScope = .trackedProcess
    ) async -> (process: [ProcessResourceSample], machine: [MachineResourceSample], selfOverheadPerSampleMs: Double) {
        let effectiveInterval = interval.isFinite ? max(0.1, interval) : 0.5
        let effectiveDuration = duration.isFinite ? max(0, duration) : 0

        let clock = ContinuousClock()
        let start = clock.now
        let deadline = start.advanced(by: .milliseconds(Int64((effectiveDuration * 1000).rounded())))

        var processSamples: [ProcessResourceSample] = []
        var machineSamples: [MachineResourceSample] = []
        var totalOverheadMs: Double = 0
        var iteration = 0

        while !Task.isCancelled {
            let sampleStart = clock.now
            let result = sampleOnce(pid: pid, scope: scope)
            let sampleElapsed = sampleStart.duration(to: clock.now)
            totalOverheadMs += Self.milliseconds(sampleElapsed)

            if let process = result.process {
                processSamples.append(process)
            }
            machineSamples.append(result.machine)
            iteration += 1

            let nextTarget = start.advanced(
                by: .milliseconds(Int64((Double(iteration) * effectiveInterval * 1000).rounded()))
            )
            if nextTarget > deadline || clock.now >= deadline {
                break
            }

            let sleepDuration = clock.now.duration(to: nextTarget)
            if sleepDuration > .zero {
                do {
                    try await Task.sleep(for: sleepDuration, clock: clock)
                } catch {
                    break
                }
            }
        }

        let meanOverheadMs = iteration > 0 ? totalOverheadMs / Double(iteration) : 0
        return (processSamples, machineSamples, meanOverheadMs)
    }

    private func sampleProcess(pid: Int32, scope: ResourceProcessScope, at now: Date) -> ProcessResourceSample? {
        guard pid > 0 else {
            processBaseline = nil
            return nil
        }

        var usage = rusage_info_v4()
        let status: Int32 = withUnsafeMutablePointer(to: &usage) { ptr in
            // proc_pid_rusage writes rusage_info_v4 directly at the buffer address
            // despite the C signature declaring `rusage_info_t *` (void **).
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { buffer in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, buffer)
            }
        }
        guard status == 0 else {
            processBaseline = nil
            return nil
        }

        let totalTicks = usage.ri_user_time &+ usage.ri_system_time
        var cpuPercent: Double?
        if let previous = processBaseline, previous.pid == pid {
            let elapsed = now.timeIntervalSince(previous.timestamp)
            if elapsed > 0, totalTicks >= previous.cpuTicks {
                let deltaTicks = totalTicks - previous.cpuTicks
                let cpuSeconds = (Double(deltaTicks) * Double(timebaseNumer)) / (Double(timebaseDenom) * 1_000_000_000.0)
                cpuPercent = max(0, (cpuSeconds / elapsed) * 100.0)
            }
        }
        processBaseline = ProcessBaseline(pid: pid, cpuTicks: totalTicks, timestamp: now)

        let residentBytes: UInt64?
        if usage.ri_resident_size > 0 {
            residentBytes = usage.ri_resident_size
        } else if usage.ri_phys_footprint > 0 {
            residentBytes = usage.ri_phys_footprint
        } else {
            residentBytes = nil
        }

        // GC time requires JVM-side observation and is intentionally left nil here.
        return ProcessResourceSample(
            timestamp: now,
            pid: pid,
            scope: scope,
            cpuPercent: cpuPercent,
            residentMemoryBytes: residentBytes,
            gcTimeSeconds: nil,
            diskReadBytes: usage.ri_diskio_bytesread,
            diskWriteBytes: usage.ri_diskio_byteswritten
        )
    }

    private func sampleMachine(at now: Date) -> MachineResourceSample {
        let hostPort = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, hostPort) }

        let cpuPercent = sampleMachineCPU(hostPort: hostPort)
        let memoryUsedBytes = sampleMachineMemoryUsed(hostPort: hostPort)
        let memoryTotalBytes = ProcessInfo.processInfo.physicalMemory
        let memoryPressure = sampleMemoryPressure()
        let thermalState = ThermalLevel(thermalState: ProcessInfo.processInfo.thermalState)
        let (rxPerSec, txPerSec) = sampleNetworkThroughput(at: now)

        return MachineResourceSample(
            timestamp: now,
            cpuPercent: cpuPercent,
            memoryUsedBytes: memoryUsedBytes,
            memoryTotalBytes: memoryTotalBytes > 0 ? memoryTotalBytes : nil,
            memoryPressure: memoryPressure,
            thermalState: thermalState,
            diskReadBytesPerSec: nil,
            diskWriteBytesPerSec: nil,
            networkRxBytesPerSec: rxPerSec,
            networkTxBytesPerSec: txPerSec
        )
    }

    private func sampleMachineCPU(hostPort: mach_port_t) -> Double? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(hostPort, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        let user = UInt64(info.cpu_ticks.0)
        let system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2)
        let nice = UInt64(info.cpu_ticks.3)
        let active = user &+ system &+ nice
        let total = active &+ idle

        defer { machineCPUBaseline = MachineCPUBaseline(active: active, total: total) }

        guard let previous = machineCPUBaseline, total > previous.total, active >= previous.active else {
            return nil
        }
        let deltaActive = active - previous.active
        let deltaTotal = total - previous.total
        return min(100, max(0, (Double(deltaActive) / Double(deltaTotal)) * 100.0))
    }

    private func sampleMachineMemoryUsed(hostPort: mach_port_t) -> UInt64? {
        var pageSize: vm_size_t = 0
        guard host_page_size(hostPort, &pageSize) == KERN_SUCCESS else { return nil }

        var vmStats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(hostPort, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        let usedPages = UInt64(vmStats.active_count)
            &+ UInt64(vmStats.wire_count)
            &+ UInt64(vmStats.compressor_page_count)
        return usedPages &* UInt64(pageSize)
    }

    private func sampleMemoryPressure() -> MemoryPressureLevel {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return .unknown
        }
        switch level {
        case 1: return .normal
        case 2: return .warning
        case 4: return .critical
        default: return .unknown
        }
    }

    /// Reads aggregate non-loopback AF_LINK byte counters only; never inspects addresses, names, or payloads.
    private func sampleNetworkThroughput(at now: Date) -> (rx: Double?, tx: Double?) {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else {
            return (nil, nil)
        }
        defer { freeifaddrs(first) }

        var rxTotal: UInt64 = 0
        var txTotal: UInt64 = 0
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let interface = current.pointee
            cursor = interface.ifa_next

            guard let addr = interface.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_LINK),
                  (interface.ifa_flags & UInt32(IFF_LOOPBACK)) == 0,
                  (interface.ifa_flags & UInt32(IFF_UP)) != 0,
                  let dataPointer = interface.ifa_data
            else {
                continue
            }

            var data = if_data()
            memcpy(&data, dataPointer, MemoryLayout<if_data>.size)
            rxTotal &+= UInt64(data.ifi_ibytes)
            txTotal &+= UInt64(data.ifi_obytes)
        }

        let previous = networkBaseline
        networkBaseline = NetworkBaseline(rxBytes: rxTotal, txBytes: txTotal, timestamp: now)

        guard let previous else { return (nil, nil) }
        let elapsed = now.timeIntervalSince(previous.timestamp)
        guard elapsed > 0, rxTotal >= previous.rxBytes, txTotal >= previous.txBytes else {
            return (nil, nil)
        }

        let rxRate = Double(rxTotal - previous.rxBytes) / elapsed
        let txRate = Double(txTotal - previous.txBytes) / elapsed
        return (rxRate, txRate)
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1000.0 + Double(components.attoseconds) / 1e15
    }
}
