import Charts
import GradleLensCore
import SwiftUI

struct PercentileLineChart: View {
    let series: MetricSeries
    @Binding var selection: Date?
    let resolution: TrendResolution
    let runs: [BuildRecord]
    let inspect: (UUID) -> Void

    private enum Band: String, CaseIterable {
        case median = "P50"
        case high = "P90"
        case tail = "P99"

        var color: Color {
            switch self {
            case .median: .blue
            case .high: .purple
            case .tail: .orange
            }
        }

        func read(_ values: TrendPercentiles) -> Double {
            switch self {
            case .median: values.p50
            case .high: values.p90
            case .tail: values.p99
            }
        }
    }

    var body: some View {
        let selected = series.buckets.first { $0.id == selection }
        let summary = selected?.values ?? series.summary
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ForEach(Band.allCases, id: \.self) { band in
                    VStack(alignment: .leading, spacing: 4) {
                        Label(band.rawValue, systemImage: "circle.fill").font(.callout.bold()).foregroundStyle(band.color)
                        Text(series.metric.display(band.read(summary)))
                            .font(.title2.weight(.semibold).monospacedDigit())
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(selected == nil ? "Full range" : "Selected \(resolution.rawValue.lowercased())")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if series.buckets.count == 1 {
                individualPoints
            } else {
                lines(selected)
            }
        }
    }

    private func lines(_ selected: TrendBucket?) -> some View {
        Chart {
            ForEach(Band.allCases, id: \.self) { band in
                ForEach(series.buckets) { point in
                    LineMark(
                        x: .value("Time", point.id),
                        y: .value(series.metric.unit, band.read(point.values)),
                        series: .value("Series", "\(band.rawValue)-\(point.segment)")
                    )
                    .foregroundStyle(band.color)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineJoin: .round, dash: band == .high ? [5, 3] : []))
                    .accessibilityLabel(band.rawValue)
                    PointMark(x: .value("Time", point.id), y: .value(series.metric.unit, band.read(point.values)))
                        .foregroundStyle(band.color)
                        .symbol(by: .value("Percentile", band.rawValue))
                        .symbolSize(point.id == selection ? 68 : series.buckets.count > 70 ? 8 : 24)
                        .accessibilityLabel("\(band.rawValue), \(point.values.count) samples")
                }
            }
            if let selected {
                RuleMark(x: .value("Interval", selected.id))
                    .foregroundStyle(Color.secondary.opacity(0.6))
            }
        }
        .chartYAxisLabel(series.metric.unit)
        .chartXScale(range: .plotDimension(padding: 10))
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onTapGesture { location in
                        guard let frame = proxy.plotFrame else { return }
                        let bounds = geometry[frame]
                        guard bounds.contains(location) else { return }
                        let x = location.x - bounds.minX
                        let nearest = series.buckets.min {
                            abs((proxy.position(forX: $0.id) ?? .infinity) - x) <
                            abs((proxy.position(forX: $1.id) ?? .infinity) - x)
                        }
                        selection = nearest?.id == selection ? nil : nearest?.id
                    }
            }
        }
        .frame(height: 210)
    }

    private var individualPoints: some View {
        let points = runs.filter { series.samples[$0.id] != nil }
        return VStack(alignment: .leading) {
            Chart {
                ForEach(Band.allCases, id: \.self) { band in
                    RuleMark(y: .value(series.metric.unit, band.read(series.summary)))
                        .foregroundStyle(band.color.opacity(0.7))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }
                ForEach(points) { run in
                    if let value = series.samples[run.id] {
                        PointMark(x: .value("Run", run.startedAt), y: .value(series.metric.unit, value))
                            .foregroundStyle(Color.primary).symbolSize(42)
                    }
                }
            }
            .chartYAxisLabel(series.metric.unit)
            .chartXScale(range: .plotDimension(padding: 10))
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle()).onTapGesture { point in
                        guard let frame = proxy.plotFrame else { return }
                        let bounds = geo[frame]
                        let nearest = points.compactMap { run -> (UUID, CGFloat)? in
                            guard let value = series.samples[run.id],
                                  let x = proxy.position(forX: run.startedAt),
                                  let y = proxy.position(forY: value) else { return nil }
                            return (run.id, hypot(point.x - bounds.minX - x, point.y - bounds.minY - y))
                        }.min { $0.1 < $1.1 }
                        if let nearest, nearest.1 < 18 { inspect(nearest.0) }
                    }
                }
            }
            .frame(height: 190)
            Text("One interval · Each point is a run. Dashed lines show the full-range percentiles.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
