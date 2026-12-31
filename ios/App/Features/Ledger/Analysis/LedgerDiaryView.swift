import SwiftUI

struct LedgerDiaryView: View {
    let diary: LedgerDiary
    @Binding var metric: LedgerDiary.Metric
    @State private var selection: Int?
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var countWidth: CGFloat = 68
    @ScaledMetric(relativeTo: .caption) private var expenseWidth: CGFloat = 134

    private var current: Int? {
        if let selection, diary.days.indices.contains(selection) { return selection }
        return diary.days.lastIndex { $0.count > 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let heading = typeSize.ledgerRow(spacing: 6)
            heading {
                Label("记账日记", systemImage: "calendar")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                if !typeSize.isAccessibilitySize { Spacer() }
                Text("已记账 \(diary.recordedDays) 天")
                    .font(.system(.headline, design: .rounded).monospacedDigit())
                    .foregroundStyle(LedgerStyle.mint)
                    .accessibilityIdentifier("diary.days")
            }
            LedgerSegments(title: "日记着色方式", choices: LedgerDiary.Metric.allCases, selection: $metric) { $0.rawValue }
            ForEach(diary.halves.indices, id: \.self) { i in
                DiaryGrid(half: diary.halves[i], metric: metric, selected: current) { selection = $0 }
            }
            legend
            Divider()
            if let current {
                readout(current)
            } else {
                Text("这一年还没有记账，点格子可以查看日期。")
                    .font(.footnote).foregroundStyle(LedgerStyle.secondary)
            }
        }
        .foregroundStyle(LedgerStyle.ink)
        .padding(16)
        .ledgerPanel()
    }

    private var legend: some View {
        let bands = metric.bands
        let width = metric == .count ? countWidth : expenseWidth
        return VStack(alignment: .leading, spacing: 8) {
            let column = GridItem(.adaptive(minimum: width), alignment: .leading)
            LazyVGrid(columns: [column], alignment: .leading, spacing: 8) {
                ForEach(bands.indices, id: \.self) { index in
                    swatch(.filled(index), bands[index].label)
                }
            }
            let states = typeSize.ledgerRow(spacing: 14)
            states {
                swatch(.empty, "未记账")
                if metric == .expense { swatch(.incomeOnly, "仅收入") }
                if diary.days.last?.future == true { swatch(.future, "未来") }
            }
        }
        .font(.caption).foregroundStyle(LedgerStyle.secondary)
    }

    private func swatch(_ shade: LedgerDiary.Shade, _ label: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2)
                .fill(shade.color)
                .overlay {
                    if shade == .incomeOnly {
                        RoundedRectangle(cornerRadius: 2).strokeBorder(LedgerStyle.mint, lineWidth: 1.5)
                    }
                }
                .frame(width: 11, height: 11)
            Text(label)
        }
    }

    // 点格定位后可逐天微调，辅助功能也能通过两个独立按钮读取相邻日期。
    private func readout(_ index: Int) -> some View {
        let day = diary.days[index]
        return HStack(spacing: 4) {
            step(-1, from: index)
            VStack(spacing: 4) {
                Text(LedgerDate.dayTitle(day.key)).font(.subheadline.weight(.semibold))
                if day.future {
                    Text("未来日期")
                } else if day.count == 0 {
                    Text("未记账")
                } else {
                    Text("\(day.count) 笔 · 支出 \(LedgerMoney.display(day.expense))")
                }
            }
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
            .font(.footnote.monospacedDigit())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("diary.readout")
            step(1, from: index)
        }
    }

    private func step(_ offset: Int, from index: Int) -> some View {
        let target = index + offset
        return Button {
            selection = target
        } label: {
            Label(offset < 0 ? "前一天" : "后一天", systemImage: offset < 0 ? "chevron.left" : "chevron.right")
                .labelStyle(.iconOnly).font(.subheadline.bold())
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .disabled(!diary.days.indices.contains(target))
        .accessibilityIdentifier(offset < 0 ? "diary.previous" : "diary.next")
    }
}

private extension LedgerDiary.Shade {
    var color: Color {
        switch self {
        case .empty: return LedgerStyle.well
        case .future: return LedgerStyle.well.opacity(0.38)
        case .incomeOnly: return .clear
        case .filled(let index): return LedgerStyle.mint.opacity([0.28, 0.5, 0.74, 1][index])
        }
    }
}

// 列对应周，行对应周一至周日。绘制和点选使用同一格距，半年首尾的空位不可选。
private struct DiaryGrid: View {
    let half: LedgerDiary.Half
    let metric: LedgerDiary.Metric
    let selected: Int?
    let select: (Int) -> Void
    private let axisSpace: CGFloat = 20

    var body: some View {
        Color.clear
            .aspectRatio(CGFloat(half.columns) / 7, contentMode: .fit)
            .padding([.leading, .top], axisSpace)
            .overlay {
                GeometryReader { proxy in
                    let pitch = max(0, proxy.size.width - axisSpace) / CGFloat(half.columns)
                    Canvas { context, _ in
                        context.translateBy(x: axisSpace, y: axisSpace)
                        drawGrid(in: &context, pitch: pitch)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { point in
                        guard pitch > 0, point.x >= axisSpace, point.y >= axisSpace,
                              let index = half.index(column: Int((point.x - axisSpace) / pitch),
                                                     row: Int((point.y - axisSpace) / pitch)) else { return }
                        select(index)
                    }
                }
            }
            .accessibilityHidden(true)
    }

    private func drawGrid(in context: inout GraphicsContext, pitch: CGFloat) {
        for (row, title) in ["一", "三", "五", "日"].enumerated() {
            context.draw(axis(title), at: CGPoint(x: -11, y: (CGFloat(row * 2) + 0.5) * pitch))
        }
        for index in half.days.indices {
            let slot = index - half.days.startIndex + half.leading
            let x = CGFloat(slot / 7) * pitch
            let y = CGFloat(slot % 7) * pitch
            let day = half.days[index]
            if day.key.hasSuffix("-01") {
                let month = day.key.dropFirst(5).prefix(2).drop(while: { $0 == "0" })
                context.draw(axis("\(month)月"), at: CGPoint(x: x, y: -11), anchor: .leading)
            }
            let cell = CGRect(x: x, y: y, width: pitch, height: pitch)
            let inset: CGFloat = selected == index ? 2 : 1
            let path = Path(roundedRect: cell.insetBy(dx: inset, dy: inset), cornerRadius: 2)
            let shade = metric.shade(for: day)
            if shade == .incomeOnly {
                context.stroke(path, with: .color(LedgerStyle.mint), lineWidth: 1.3)
            } else {
                context.fill(path, with: .color(shade.color))
            }
            // 选中描边留在格子外侧，保留仅收入日的绿色轮廓。
            if selected == index {
                let border = Path(roundedRect: cell.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 2.5)
                context.stroke(border, with: .color(LedgerStyle.ink), lineWidth: 1)
            }
        }
    }

    private func axis(_ title: String) -> Text {
        Text(title).font(.system(size: 11)).foregroundColor(LedgerStyle.secondary)
    }
}
