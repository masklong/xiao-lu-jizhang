import SwiftUI
import Charts

struct AnalysisTrend: View {
    let points: [TrendPoint]
    let unit: ReportPeriod.Unit
    let bars: Bool
    let inspect: (TrendPoint?) -> Void
    @State private var selection = TrendSelection.automatic
    @Environment(\.dynamicTypeSize) private var typeSize

    // 最高刻度以网格线为中心，给上半行留出空间，避免图形淡换时被容器裁掉。
    @ScaledMetric(relativeTo: .caption2) private var axisInset: CGFloat = 9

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
            // 折线和柱图共用同一选点，只淡换图形，不对每个数据点插值。
            ZStack {
                plot.id(bars).transition(.opacity)
            }
            .ledgerMotion(.feedback, value: bars)
            TrendReadout(points: points, unit: unit, selection: $selection, inspect: inspect)
        }
    }

    private var plot: some View {
        Chart {
            ForEach(points) { point in
                marks(point)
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
                            .foregroundStyle(LedgerStyle.secondary)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(minimumStride: 0.01, desiredCount: 4)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6, dash: [3, 4]))
                    .foregroundStyle(LedgerStyle.ink.opacity(0.12))
                AxisValueLabel {
                    if let amount = value.as(Double.self) {
                        Text(amount, format: .number.notation(.compactName).precision(.fractionLength(0...2)))
                            .font(.caption2)
                            .foregroundStyle(LedgerStyle.secondary)
                    }
                }
            }
        }
        .chartOverlay { proxy in
            TrendGuide(proxy: proxy, points: points, bars: bars, selection: $selection)
        }
        .frame(height: typeSize.isAccessibilitySize ? 188 : 144)
        .padding(.top, axisInset)
    }

    @ChartContentBuilder
    private func marks(_ point: TrendPoint) -> some ChartContent {
        if bars {
            // 连续数值横轴没有分类带宽。在数据坐标中明确柱子的左右边界，兼容 iOS 18。
            RectangleMark(xStart: .value("起点", Double(point.id) - 0.33),
                          xEnd: .value("终点", Double(point.id) + 0.33),
                          yStart: .value("基线", 0.0), yEnd: .value("金额", point.yuan))
                .foregroundStyle(LedgerStyle.signal.gradient)
                .cornerRadius(5)
                .accessibilityLabel(point.title(for: unit))
                .accessibilityValue(LedgerMoney.display(point.amount))
        } else if points.count == 1 {
            PointMark(x: .value("周期", Double(point.id)), y: .value("金额", point.yuan))
                .foregroundStyle(LedgerStyle.signal)
                .symbolSize(90)
                .accessibilityLabel(point.title(for: unit))
                .accessibilityValue(LedgerMoney.display(point.amount))
        } else {
            LineMark(x: .value("周期", Double(point.id)), y: .value("金额", point.yuan))
                .foregroundStyle(LedgerStyle.signal)
                .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                .symbol(.circle).symbolSize(point.amount > 0 ? 20 : 0)
                .accessibilityLabel(point.title(for: unit))
                .accessibilityValue(LedgerMoney.display(point.amount))
        }
    }
}

// 拖动只更新游标和读数，不让整条折线、坐标轴和每笔辅助说明跟着重算。
private struct TrendGuide: View {
    let proxy: ChartProxy
    let points: [TrendPoint]
    let bars: Bool
    @Binding var selection: TrendSelection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            if let area = proxy.plotFrame {
                let frame = geometry[area]
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { location in
                        select(location, frame: frame, tapping: true)
                    }
                    .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { drag in
                        guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
                        select(drag.location, frame: frame, tapping: false)
                    })
                if let point = selection.highlighted(in: points), !bars || selection != .automatic,
                   let position = proxy.position(for: (x: Double(point.id), y: point.yuan)) {
                    let x = frame.minX + position.x
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: frame.minY))
                        path.addLine(to: CGPoint(x: 0, y: frame.maxY))
                    }
                    .stroke(LedgerStyle.ink.opacity(0.38), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    .offset(x: x)
                    .allowsHitTesting(false)
                    if !bars {
                        Circle().fill(LedgerStyle.surface)
                            .stroke(LedgerStyle.signal, lineWidth: 2.5)
                            .frame(width: 10, height: 10)
                            .position(x: x, y: frame.minY + position.y)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func select(_ location: CGPoint, frame: CGRect, tapping: Bool) {
        guard frame.contains(location), let position = proxy.value(atX: location.x - frame.minX, as: Double.self) else { return }
        var next = selection
        next.select(at: position, in: points, tapping: tapping)
        guard next != selection else { return }
        // 只给点按加过渡。横向拖动随手指立即更新，也能打断上一轮点按。
        let animation = tapping ? LedgerMotion.feedback.animation(reduceMotion: reduceMotion) : nil
        withAnimation(animation) { selection = next }
    }
}

private struct TrendReadout: View {
    let points: [TrendPoint]
    let unit: ReportPeriod.Unit
    @Binding var selection: TrendSelection
    let inspect: (TrendPoint?) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let current = selection.highlighted(in: points)
        // 横排时让读数保持同一基线，滑过大额与零值时不换行。大字号让读数独占一行。
        let stacked = typeSize >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        layout {
            if let current {
                Text("\(current.title(for: unit)) · \(LedgerMoney.display(current.amount))")
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(LedgerStyle.ink)
                    .lineLimit(stacked ? nil : 1)
                    .minimumScaleFactor(0.65)
                    .frame(minHeight: 44, alignment: .leading)
                    .contentTransition(.opacity)
                    .accessibilityIdentifier("analysis.highlight")
            } else {
                Text(unit == .day ? "按记账顺序，点图看金额" : "点图看金额，再点取消")
                    .font(.footnote).foregroundStyle(LedgerStyle.secondary)
            }
            if !stacked { Spacer(minLength: 4) }
            if current != nil {
                Button {
                    withAnimation(LedgerMotion.feedback.animation(reduceMotion: reduceMotion)) { selection = .cleared }
                } label: {
                    Label("取消选点", systemImage: "xmark.circle.fill")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(LedgerStyle.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .ledgerPress()
                .accessibilityIdentifier("analysis.clearPoint")
            }
            let target = current.flatMap { $0.amount > 0 ? $0 : nil }
            Button {
                inspect(target)
            } label: {
                HStack(spacing: 4) {
                    Text(target == nil ? "本期明细" : "查看明细").contentTransition(.opacity)
                    Image(systemName: "chevron.right").font(.caption.bold())
                }
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: true, vertical: false)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .ledgerPress()
            .foregroundStyle(LedgerStyle.accent)
            .accessibilityIdentifier(target == nil ? "analysis.allEntries" : "analysis.inspectPoint")
        }
    }
}

struct AnalysisChartMode: View {
    enum Mode: String { case line, bar, list }
    @Binding var mode: Mode
    @Namespace private var highlight

    var body: some View {
        HStack(spacing: 2) {
            chartButton(.line, "折线图", "chart.xyaxis.line")
            chartButton(.bar, "柱状图", "chart.bar.fill")
            chartButton(.list, "趋势清单", "list.bullet")
        }
        .ledgerMotion(.selection, value: mode)
    }

    private func chartButton(_ choice: Mode, _ title: String, _ symbol: String) -> some View {
        let selected = mode == choice
        return Button {
            mode = choice
        } label: {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.body.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Capsule())
        }
        .ledgerPress()
        .ledgerSelection(selected, in: highlight)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("analysis." + choice.rawValue)
    }
}

// 与图表复用同一组时间点。零值也能逐行朗读，只有存在流水的点才能进入明细。
struct AnalysisTrendList: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let points: [TrendPoint]
    let unit: ReportPeriod.Unit
    let expense: Bool
    let inspect: (TrendPoint) -> Void

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(points) { point in
                let title = point.title(for: unit)
                let amount = LedgerMoney.display(point.amount)
                let label = title + (expense ? "，支出 " : "，收入 ") + amount
                let identifier = "analysis.point.\(point.id)"
                let row = HStack {
                    let layout = typeSize.ledgerRow(spacing: 8)
                    layout {
                        Text(title).ledgerReplacement(title)
                        if !typeSize.isAccessibilitySize { Spacer() }
                        Text(amount).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                            .ledgerNumber(point.amount)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").font(.caption)
                        .foregroundStyle(LedgerStyle.secondary)
                        .opacity(point.amount > 0 ? 1 : 0)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                if point.amount > 0 {
                    Button { inspect(point) } label: { row }
                        .ledgerPress()
                        .accessibilityLabel(label)
                        .accessibilityHint("查看明细")
                        .accessibilityIdentifier(identifier)
                } else {
                    row.foregroundStyle(LedgerStyle.secondary)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(label)
                        .accessibilityIdentifier(identifier)
                }
            }
        }
        .font(.subheadline)
    }
}

struct CategoryDistribution: View {
    let categories: [CategoryTotal]
    let expense: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 20))
        let tied = categories.prefix { $0.amount == categories.first?.amount }
        layout {
            Chart(categories) { category in
                SectorMark(angle: .value("占比", NSDecimalNumber(decimal: category.share).doubleValue),
                           innerRadius: .ratio(0.7), angularInset: categories.count > 1 ? 1 : 0)
                    .foregroundStyle(LedgerCategory.appearance(category.id).color)
            }
            .frame(width: 100, height: 100)
            .ledgerMotion(value: categories.map(\.share))
            .ledgerMotion(value: categories.map(\.id))
            .overlay {
                if let leading = categories.first, tied.count == 1 {
                    CategoryIcon(category: leading.id, expense: expense).ledgerMotion(.feedback, value: leading.id)
                }
            }
            .ledgerMotion(.feedback, value: tied.count == 1)
            .accessibilityHidden(true)
            if let leading = categories.first {
                VStack(alignment: .leading, spacing: 6) {
                    Text(tied.count == 1 ? "占比最高" : "\(tied.count) 类并列最高")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .ledgerReplacement(tied.count)
                    let title = tied.count == 1 ? leading.id : "每类占比"
                    Text(title).font(.headline).ledgerReplacement(title)
                    Text(leading.shareText)
                        .font(.system(.title, design: .rounded, weight: .bold))
                        .foregroundStyle(LedgerStyle.accent)
                        .ledgerNumber(leading.share)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.55)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
