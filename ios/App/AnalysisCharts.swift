import SwiftUI
import Charts

struct AnalysisTrend: View {
    let points: [TrendPoint]
    let unit: ReportPeriod.Unit
    @Binding var bars: Bool
    @State private var selection: Double?

    private var current: TrendPoint? {
        TrendPoint.highlighted(in: points, at: selection)
    }

    private var labels: [Double] {
        guard points.count > 7 else { return points.map { Double($0.id) } }
        let last = points.count - 1
        return (0...5).map { Double(last * $0 / 5) }
    }

    // 末端留给日期标签，避免小屏上最后一天的文字被裁掉。
    private var domain: ClosedRange<Double> {
        let margin = max(0.65, Double(points.count) * 0.06)
        return -margin...(Double(max(0, points.count - 1)) + margin)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text(unit == .day ? "逐笔趋势" : "收支趋势").font(.headline)
                Spacer()
                chartButton(false)
                chartButton(true)
            }
            Chart {
                ForEach(points) { point in
                    marks(point)
                }
                if let current {
                    RuleMark(x: .value("所选位置", Double(current.id)))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .foregroundStyle(LedgerStyle.ink.opacity(0.5))
                }
            }
            .chartXScale(domain: domain)
            .chartYScale(domain: .automatic(includesZero: true))
            .chartXAxis {
                AxisMarks(values: labels) { value in
                    if let x = value.as(Double.self), let index = Int(exactly: x), points.indices.contains(index) {
                        AxisValueLabel(anchor: .top) { Text(points[index].label).font(.caption2) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(minimumStride: 0.01, desiredCount: 4)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let amount = value.as(Double.self) {
                            Text(amount, format: .number.notation(.compactName).precision(.fractionLength(0...2)))
                                .font(.caption2)
                        }
                    }
                }
            }
            .chartXSelection(value: $selection)
            .onChange(of: points) { _, _ in selection = nil }
            .frame(height: 158)
            if let current {
                Text("\(unit == .week ? "周" : "")\(current.label) · \(LedgerMoney.display(current.amount))")
                    .font(.footnote.weight(.medium)).foregroundStyle(LedgerStyle.accent)
                    .accessibilityIdentifier("analysis.highlight")
            } else {
                Text("单位为元，轻点图表查看金额")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(LedgerStyle.surface, in: RoundedRectangle(cornerRadius: 22))
    }

    @ChartContentBuilder
    private func marks(_ point: TrendPoint) -> some ChartContent {
        if bars {
            // 连续数值横轴没有分类带宽。在数据坐标中明确柱子的左右边界，兼容 iOS 18。
            RectangleMark(xStart: .value("起点", Double(point.id) - 0.33),
                          xEnd: .value("终点", Double(point.id) + 0.33),
                          yStart: .value("基线", 0.0), yEnd: .value("金额", point.yuan))
                .foregroundStyle(LedgerStyle.accent)
                .cornerRadius(3)
                .accessibilityLabel(point.label)
                .accessibilityValue(LedgerMoney.display(point.amount))
        } else if points.count == 1 {
            PointMark(x: .value("周期", Double(point.id)), y: .value("金额", point.yuan))
                .foregroundStyle(LedgerStyle.accent)
                .symbolSize(90)
                .accessibilityLabel(point.label)
                .accessibilityValue(LedgerMoney.display(point.amount))
        } else {
            AreaMark(x: .value("周期", Double(point.id)), y: .value("金额", point.yuan))
                .foregroundStyle(LinearGradient(colors: [LedgerStyle.accent.opacity(0.32), LedgerStyle.accent.opacity(0.02)],
                                                startPoint: .top, endPoint: .bottom))
                .accessibilityHidden(true)
            LineMark(x: .value("周期", Double(point.id)), y: .value("金额", point.yuan))
                .foregroundStyle(LedgerStyle.accent)
                .lineStyle(StrokeStyle(lineWidth: 2.5, lineJoin: .round))
                .symbol(.circle).symbolSize(18)
                .accessibilityLabel(point.label)
                .accessibilityValue(LedgerMoney.display(point.amount))
        }
    }

    private func chartButton(_ column: Bool) -> some View {
        let selected = bars == column
        return Button {
            bars = column
        } label: {
            Label(column ? "柱状图" : "折线图", systemImage: column ? "chart.bar.fill" : "chart.xyaxis.line")
                .labelStyle(.iconOnly)
                .foregroundStyle(selected ? LedgerStyle.forest : LedgerStyle.ink)
                .frame(width: 42, height: 38)
                .background(selected ? LedgerStyle.honey : LedgerStyle.paper, in: Capsule())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(column ? "analysis.bar" : "analysis.line")
    }
}

struct CategoryDistribution: View {
    let categories: [CategoryTotal]

    var body: some View {
        HStack(spacing: 18) {
            Chart(categories) { category in
                SectorMark(angle: .value("占比", NSDecimalNumber(decimal: category.share).doubleValue),
                           innerRadius: .ratio(0.64), angularInset: categories.count > 1 ? 1 : 0)
                    .foregroundStyle(LedgerCategory.appearance(category.id).color)
            }
            .frame(width: 116, height: 116)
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
