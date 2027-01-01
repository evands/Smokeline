import Charts
import GrillKit
import SwiftUI

/// The cook so far: pit and probe temperatures over time.
struct HistoryCard: View {
    let history: [HistoryPoint]
    let config: CookConfig
    let celsius: Bool

    @State private var span = Span.threeHours
    /// Where a finger is on the chart, while one is.
    @State private var touched: Date?

    enum Span: String, CaseIterable, Identifiable {
        case hour = "1 h", threeHours = "3 h", all = "All"

        var id: String { rawValue }

        var seconds: Int? {
            switch self {
            case .hour: return 3600
            case .threeHours: return 3 * 3600
            case .all: return nil
            }
        }
    }

    private struct Sample: Identifiable {
        let id: Int
        let series: String
        let time: Date
        let value: Int
    }

    private struct Plot {
        var samples: [Sample] = []
        var names: [String] = []
        var colors: [Color] = []
        var setpoint: Int?
        /// The moments drawn, oldest first, for reading one back under a finger.
        var moments: [Moment] = []
    }

    /// Every line's value at one time.
    private struct Moment {
        let time: Date
        var values: [Value] = []

        struct Value: Identifiable {
            let id: String
            let color: Color
            let value: Int
        }
    }

    /// The drawn moment nearest to where the finger is.
    private func moment(at date: Date?, in plot: Plot) -> Moment? {
        guard let date else { return nil }
        return plot.moments.min { abs($0.time.timeIntervalSince(date)) < abs($1.time.timeIntervalSince(date)) }
    }

    /// The points in the chosen span, thinned to about 240 per line.
    private var plot: Plot {
        let cutoff = span.seconds.map { (history.last?.t ?? 0) - $0 } ?? 0
        let visible = history.filter { $0.t >= cutoff }
        let stride = max(1, visible.count / 240)
        let thinned = visible.enumerated().filter { $0.offset % stride == 0 || $0.offset == visible.count - 1 }.map(\.element)

        var result = Plot()
        result.moments = thinned.map { Moment(time: $0.t.asDate) }
        var id = 0
        func add(_ name: String, _ color: Color, _ value: (HistoryPoint) -> Int?) {
            let points = thinned.enumerated().compactMap { i, point in value(point).map { (i, point.t, $0) } }
            guard !points.isEmpty else { return }
            result.names.append(name)
            result.colors.append(color)
            for (i, t, v) in points {
                let shown = Temperature.display(v, celsius: celsius)
                result.samples.append(Sample(id: id, series: name, time: t.asDate, value: shown))
                result.moments[i].values.append(.init(id: name, color: color, value: shown))
                id += 1
            }
        }
        add("Pit", Theme.ember) { $0.pit }
        for i in 0..<GrillStatus.probeCount where config.probes[i].enabled {
            add(config.probes[i].name(index: i), Theme.probe(i)) { $0.probes.indices.contains(i) ? $0.probes[i] : nil }
        }
        result.setpoint = visible.last?.set.map { Temperature.display($0, celsius: celsius) }
        return result
    }

    var body: some View {
        let plot = plot
        let picked = moment(at: touched, in: plot)
        Card {
            VStack(alignment: .leading, spacing: 12) {
                ZStack {
                    HStack {
                        Text("History")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Picker("Span", selection: $span) {
                            ForEach(Span.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 170)
                    }
                    .opacity(picked == nil ? 1 : 0)
                    .allowsHitTesting(picked == nil)
                    // While a finger is on the chart, its readings take the heading's place.
                    if let picked {
                        HStack(spacing: 10) {
                            Text(picked.time.formatted(date: .omitted, time: .shortened))
                                .font(.subheadline.weight(.semibold))
                            ForEach(picked.values) { value in
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(value.color)
                                        .frame(width: 7, height: 7)
                                    Text("\(value.value)°")
                                        .accessibilityLabel("\(value.id) \(value.value)°")
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .font(.subheadline)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    }
                }
                Chart {
                    if let setpoint = plot.setpoint {
                        RuleMark(y: .value("Setpoint", setpoint))
                            .foregroundStyle(Theme.ember.opacity(0.45))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    }
                    ForEach(plot.samples) { sample in
                        LineMark(x: .value("Time", sample.time), y: .value("Temperature", sample.value))
                            .foregroundStyle(by: .value("Series", sample.series))
                            .interpolationMethod(.monotone)
                    }
                    if let picked {
                        RuleMark(x: .value("Time", picked.time))
                            .foregroundStyle(Color.white.opacity(0.35))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                        ForEach(picked.values) { value in
                            PointMark(x: .value("Time", picked.time), y: .value("Temperature", value.value))
                                .foregroundStyle(by: .value("Series", value.id))
                                .symbolSize(60)
                        }
                    }
                }
                .chartXSelection(value: $touched)
                .chartForegroundStyleScale(domain: plot.names, range: plot.colors)
                .chartYScale(domain: .automatic(includesZero: false))
                .chartYAxis {
                    AxisMarks(position: .leading) { value in
                        AxisGridLine().foregroundStyle(Theme.track)
                        AxisValueLabel {
                            if let v = value.as(Int.self) { Text("\(v)°") }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine().foregroundStyle(Theme.track)
                        AxisValueLabel(format: .dateTime.hour().minute())
                    }
                }
                .chartLegend(position: .bottom, alignment: .leading, spacing: 10)
                .frame(height: 210)
            }
        }
    }
}
