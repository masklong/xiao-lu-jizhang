import SwiftUI
import Charts

struct AnalysisTrend: View {
    let points: [TrendPoint]
    let unit: ReportPeriod.Unit
    let bars: Bool
    @State private var selection: Double?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var typeSize

    private var current: TrendPoint? {
        TrendPoint.highlighted(in: points, at: selection)
    }

    private var labels: [Double] {
        let steps = typeSize.isAccessibilitySize ? 2 : 5
        guard points.count > steps + 2 else { return points.map { Double($0.id) } }
        let last = points.count - 1
        return (0...steps).map { Double(last * $0 / steps) }
    }

    // 末端留给日期标签，避免小屏上最后一天的文字被裁掉。
    private var domain: ClosedRange<Double> {
        let margin = max(0.65, Double(points.count) * (typeSize.isAccessibilitySize ? 0.15 : 0.06))
        return -margin...(Double(max(0, points.count - 1)) + margin)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(points) { point in
                    marks(point)
                }
                if let current {
                    if !bars || selection != nil {
                        RuleMark(x: .value("所选位置", Double(current.id)))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
                            .foregroundStyle(LedgerStyle.ink.opacity(0.38))
                            .accessibilityHidden(true)
                    }
                    if !bars {
                        PointMark(x: .value("周期", Double(current.id)), y: .value("金额", current.yuan))
                            .symbol {
                                Circle().fill(LedgerStyle.honey)
                                    .stroke(LedgerStyle.accent, lineWidth: 2)
                                    .frame(width: 10, height: 10)
                            }
                            .accessibilityHidden(true)
                    }
                }
            }
            .chartXScale(domain: domain)
            .chartYScale(domain: .automatic(includesZero: true))
            .chartXAxis {
                AxisMarks(values: labels) { value in
                    if let x = value.as(Double.self), let index = Int(exactly: x), points.indices.contains(index) {
                        AxisValueLabel(anchor: .top) {
                            Text(points[index].label)
                                .font(.caption2)
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                                .foregroundStyle(LedgerStyle.ink.opacity(0.76))
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(minimumStride: 0.01, desiredCount: 4)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6, dash: [3, 4]))
                        .foregroundStyle(LedgerStyle.ink.opacity(0.24))
                    AxisValueLabel {
                        if let amount = value.as(Double.self) {
                            Text(amount, format: .number.notation(.compactName).precision(.fractionLength(0...2)))
                                .font(.caption2)
                                .foregroundStyle(LedgerStyle.ink.opacity(0.76))
                        }
                    }
                }
            }
            .chartXSelection(value: $selection)
            .onChange(of: points) { _, _ in selection = nil }
            .frame(height: typeSize.isAccessibilitySize ? 188 : 144)
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                Text(unit == .day ? "逐笔趋势（元）" : "收支趋势（元）")
                    .font(.footnote).foregroundStyle(LedgerStyle.ink.opacity(0.76))
                if !typeSize.isAccessibilitySize { Spacer() }
                if let current {
                    Text("\(unit == .week ? "周" : "")\(current.label) · \(LedgerMoney.display(current.amount))")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(LedgerStyle.ink)
                        .accessibilityIdentifier("analysis.highlight")
                } else {
                    Text("轻点图表查看金额")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ChartContentBuilder
    private func marks(_ point: TrendPoint) -> some ChartContent {
        if bars {
            // 连续数值横轴没有分类带宽。在数据坐标中明确柱子的左右边界，兼容 iOS 18。
            RectangleMark(xStart: .value("起点", Double(point.id) - 0.33),
                          xEnd: .value("终点", Double(point.id) + 0.33),
                          yStart: .value("基线", 0.0), yEnd: .value("金额", point.yuan))
                .foregroundStyle(LedgerStyle.accent.gradient)
                .cornerRadius(4)
                .accessibilityLabel(point.label)
                .accessibilityValue(LedgerMoney.display(point.amount))
        } else if points.count == 1 {
            PointMark(x: .value("周期", Double(point.id)), y: .value("金额", point.yuan))
                .foregroundStyle(LedgerStyle.accent)
                .symbolSize(90)
                .accessibilityLabel(point.label)
                .accessibilityValue(LedgerMoney.display(point.amount))
        } else {
            if !reduceTransparency {
                AreaMark(x: .value("周期", Double(point.id)), y: .value("金额", point.yuan))
                    .foregroundStyle(LinearGradient(colors: [LedgerStyle.accent.opacity(0.26), LedgerStyle.accent.opacity(0.01)],
                                                    startPoint: .top, endPoint: .bottom))
                    .accessibilityHidden(true)
            }
            LineMark(x: .value("周期", Double(point.id)), y: .value("金额", point.yuan))
                .foregroundStyle(LedgerStyle.accent)
                .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                .symbol(.circle).symbolSize(point.amount > 0 ? 20 : 0)
                .accessibilityLabel(point.label)
                .accessibilityValue(LedgerMoney.display(point.amount))
        }
    }
}

struct AnalysisChartMode: View {
    @Binding var bars: Bool

    var body: some View {
        HStack(spacing: 2) {
            chartButton(false)
            chartButton(true)
        }
    }

    private func chartButton(_ column: Bool) -> some View {
        let selected = bars == column
        return Button {
            bars = column
        } label: {
            Label(column ? "柱状图" : "折线图", systemImage: column ? "chart.bar.fill" : "chart.xyaxis.line")
                .labelStyle(.iconOnly)
                .font(.body.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .ledgerSelection(selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(column ? "analysis.bar" : "analysis.line")
    }
}

struct CategoryDistribution: View {
    let categories: [CategoryTotal]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 20))
        layout {
            Chart(categories) { category in
                SectorMark(angle: .value("占比", NSDecimalNumber(decimal: category.share).doubleValue),
                           innerRadius: .ratio(0.7), angularInset: categories.count > 1 ? 1 : 0)
                    .foregroundStyle(LedgerCategory.appearance(category.id).color.gradient)
            }
            .frame(width: 100, height: 100)
            .overlay {
                if let leading = categories.first {
                    CategoryIcon(category: leading.id)
                }
            }
            .accessibilityHidden(true)
            if let leading = categories.first {
                VStack(alignment: .leading, spacing: 6) {
                    Text("占比最高").font(.subheadline).foregroundStyle(.secondary)
                    Text(leading.id).font(.headline)
                    Text(leading.share, format: .percent.precision(.fractionLength(0...1)))
                        .font(.system(.title, design: .rounded, weight: .bold))
                        .foregroundStyle(LedgerStyle.accent)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.55)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
