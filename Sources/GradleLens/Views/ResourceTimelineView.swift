import Charts
import GradleLensCore
import SwiftUI

struct ResourceTimelineView: View {
    let timeline: ResourceTimeline

    var body: some View {
        RunPanel {
            header
            if timeline.isAppClosedMissing {
                appClosedState
            } else {
                processSection
                Divider()
                machineSection
                if !timeline.gaps.isEmpty {
                    Divider()
                    gapsSection
                }
            }
            Divider()
            coverageSection
            privacyFootnote
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Label("Resource timeline", systemImage: "waveform.path.ecg")
                .font(.headline)
            if let scope = timeline.processScope {
                scopeBadge(scope.rawValue, color: .accentColor)
            }
            Spacer()
            Text("Every \(DurationFormat.display(timeline.samplingInterval)) · \(DurationFormat.display(timeline.runDuration)) run")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private var appClosedState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("No resource samples recorded", systemImage: "moon.zzz")
                .font(.subheadline.weight(.semibold))
            Text("GradleLens was closed during this build, so CPU, memory, thermal, pressure, disk, and network samples are missing. Missing samples are never shown as zero.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
        .accessibilityElement(children: .combine)
    }

    private var processSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Process activity")
                    .font(.subheadline.weight(.semibold))
                scopeBadge(timeline.processScope?.rawValue ?? "Process unavailable", color: timeline.processScope == nil ? .orange : .blue)
                Spacer()
                Text("\(timeline.processSamples.count) samples")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if timeline.isProcessUnavailable || timeline.processSamples.isEmpty {
                Label("Process-scoped samples were unavailable for this run. Machine-wide conditions below are shown separately.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 12) {
                    RunMetric("Peak CPU", percentLabel(timeline.peakProcessCPUPercent))
                    RunMetric("Peak RSS", bytesLabel(timeline.peakProcessMemoryBytes))
                    RunMetric("GC time", timeline.peakProcessGCTimeSeconds.map(DurationFormat.display) ?? "Not observed")
                    RunMetric("Disk I/O", processDiskLabel)
                }

                if hasProcessCPUPoints {
                    processCPUChart
                }
                if hasProcessMemoryPoints {
                    processMemoryChart
                }
            }
        }
    }

    private var machineSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Machine-wide conditions")
                    .font(.subheadline.weight(.semibold))
                scopeBadge(ResourceProcessScope.machineWide.rawValue, color: .secondary)
                Spacer()
                Text("\(timeline.machineSamples.count) samples")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if timeline.machineSamples.isEmpty {
                Text("No machine-wide samples were captured for this run.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 12) {
                    RunMetric("Thermal peak", timeline.peakThermalState.rawValue)
                    RunMetric("Memory pressure", timeline.peakMemoryPressure.rawValue)
                    RunMetric("Machine CPU peak", percentLabel(timeline.peakMachineCPUPercent))
                    RunMetric("Network peak", networkPeakLabel)
                }

                if let used = timeline.peakMachineMemoryUsedBytes,
                   let total = timeline.machineMemoryTotalBytes {
                    LabeledContent("Peak machine memory") {
                        Text("\(bytesLabel(used)) / \(bytesLabel(total))")
                            .font(.callout.monospacedDigit())
                    }
                }

                if hasThermalObservations {
                    thermalTimelineStrip
                }
            }
        }
    }

    private var processCPUChart: some View {
        let points = timeline.processSamples.compactMap { sample -> (offset: Double, value: Double)? in
            guard let cpu = sample.cpuPercent else { return nil }
            return (sample.offsetSeconds(from: timeline.runStartedAt), cpu)
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text("Process CPU (%)")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Chart {
                gapMarks
                ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                    AreaMark(
                        x: .value("Time (s)", point.offset),
                        y: .value("CPU %", point.value)
                    )
                    .foregroundStyle(Color.accentColor.opacity(0.16))
                    LineMark(
                        x: .value("Time (s)", point.offset),
                        y: .value("CPU %", point.value)
                    )
                    .foregroundStyle(Color.accentColor)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                }
            }
            .chartXScale(domain: 0...max(timeline.runDuration, 0.1))
            .chartXAxisLabel("Elapsed (s)")
            .chartYAxisLabel("%")
            .frame(height: 110)
            .accessibilityLabel("Process CPU chart with \(points.count) samples")
        }
    }

    private var processMemoryChart: some View {
        let points = timeline.processSamples.compactMap { sample -> (offset: Double, valueMB: Double)? in
            guard let bytes = sample.residentMemoryBytes else { return nil }
            return (sample.offsetSeconds(from: timeline.runStartedAt), Double(bytes) / 1_048_576.0)
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text("Process resident memory (MiB)")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Chart {
                gapMarks
                ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                    AreaMark(
                        x: .value("Time (s)", point.offset),
                        y: .value("MiB", point.valueMB)
                    )
                    .foregroundStyle(Color.teal.opacity(0.16))
                    LineMark(
                        x: .value("Time (s)", point.offset),
                        y: .value("MiB", point.valueMB)
                    )
                    .foregroundStyle(Color.teal)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                }
            }
            .chartXScale(domain: 0...max(timeline.runDuration, 0.1))
            .chartXAxisLabel("Elapsed (s)")
            .chartYAxisLabel("MiB")
            .frame(height: 110)
            .accessibilityLabel("Process resident memory chart with \(points.count) samples")
        }
    }

    @ChartContentBuilder
    private var gapMarks: some ChartContent {
        ForEach(timeline.samplingGaps) { gap in
            RectangleMark(
                xStart: .value("Gap start", gap.startOffset),
                xEnd: .value("Gap end", gap.endOffset)
            )
            .foregroundStyle(Color.orange.opacity(0.14))
        }
    }

    private var thermalTimelineStrip: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Machine thermal state over time")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Chart {
                gapMarks
                ForEach(Array(timeline.machineSamples.enumerated()), id: \.offset) { _, sample in
                    PointMark(
                        x: .value("Time (s)", sample.offsetSeconds(from: timeline.runStartedAt)),
                        y: .value("State", sample.thermalState.rawValue)
                    )
                    .foregroundStyle(thermalColor(sample.thermalState))
                    .symbolSize(36)
                }
            }
            .chartXScale(domain: 0...max(timeline.runDuration, 0.1))
            .chartXAxisLabel("Elapsed (s)")
            .frame(height: 82)
            .accessibilityLabel("Machine thermal state peak \(timeline.peakThermalState.rawValue)")
        }
    }

    private var gapsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Sampling gaps · \(timeline.gaps.count)", systemImage: "pause.rectangle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
            ForEach(timeline.gaps) { gap in
                HStack(spacing: 8) {
                    Text(gap.reason.rawValue)
                        .font(.callout.weight(.medium))
                    Spacer()
                    Text("+\(DurationFormat.display(gap.startOffset)) to +\(DurationFormat.display(gap.endOffset)) (\(DurationFormat.display(gap.duration)))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var coverageSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Metric coverage")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(timeline.coverage.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 10)], alignment: .leading, spacing: 6) {
                ForEach(timeline.coverage.items) { item in
                    HStack(spacing: 6) {
                        Image(systemName: coverageIcon(item.state))
                            .foregroundStyle(coverageColor(item.state))
                            .accessibilityHidden(true)
                        Text(item.label)
                            .font(.caption.weight(.medium))
                        Spacer(minLength: 4)
                        Text(item.state.rawValue)
                            .font(.caption)
                            .foregroundStyle(item.state.isObserved ? .primary : .secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(item.label), \(item.scopeLabel), \(item.state.rawValue)")
                }
            }
        }
    }

    private var privacyFootnote: some View {
        Text("Machine-wide pressure, thermal state, and aggregate interface byte counters are kept separate from Gradle daemon process activity. No URLs, IP addresses, hostnames, or payloads are collected.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func scopeBadge(_ label: String, color: Color) -> some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }

    private var hasProcessCPUPoints: Bool {
        timeline.processSamples.contains { $0.cpuPercent != nil }
    }

    private var hasProcessMemoryPoints: Bool {
        timeline.processSamples.contains { $0.residentMemoryBytes != nil }
    }

    private var hasThermalObservations: Bool {
        timeline.machineSamples.contains { $0.thermalState != .unknown }
    }

    private var processDiskLabel: String {
        let read = timeline.processDiskReadDeltaBytes
        let write = timeline.processDiskWriteDeltaBytes
        guard read != nil || write != nil else { return "—" }
        let readText = read.map { bytesLabel($0) } ?? "—"
        let writeText = write.map { bytesLabel($0) } ?? "—"
        return "R \(readText) / W \(writeText)"
    }

    private var networkPeakLabel: String {
        let rx = timeline.peakNetworkRxBytesPerSec
        let tx = timeline.peakNetworkTxBytesPerSec
        guard rx != nil || tx != nil else { return "—" }
        let rxText = rx.map { rateLabel($0) } ?? "—"
        let txText = tx.map { rateLabel($0) } ?? "—"
        return "Rx \(rxText) / Tx \(txText)"
    }

    private func percentLabel(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.1f%%", value)
    }

    private func bytesLabel(_ bytes: UInt64?) -> String {
        guard let bytes else { return "—" }
        return ByteFormat.display(Int64(min(bytes, UInt64(Int64.max))))
    }

    private func rateLabel(_ bytesPerSec: Double) -> String {
        let clamped = Int64(min(max(0, bytesPerSec), Double(Int64.max)))
        return "\(ByteFormat.display(clamped))/s"
    }

    private func thermalColor(_ level: ThermalLevel) -> Color {
        switch level {
        case .nominal: .green
        case .fair: .yellow
        case .serious: .orange
        case .critical: .red
        case .unknown: .secondary
        }
    }

    private func coverageIcon(_ state: EvidenceState) -> String {
        switch state {
        case .observed: "checkmark.circle.fill"
        case .empty: "circle.dotted"
        case .partial: "exclamationmark.triangle.fill"
        case .disabled: "minus.circle"
        case .missing: "questionmark.circle"
        }
    }

    private func coverageColor(_ state: EvidenceState) -> Color {
        switch state {
        case .observed: .green
        case .empty: .teal
        case .partial: .orange
        case .disabled: .secondary
        case .missing: .secondary
        }
    }
}
