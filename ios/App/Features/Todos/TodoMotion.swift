import SwiftUI

// 只测量纸面内的勾选与进度槽。滚动不改变相对位置，也不会牵动整页布局。
struct TodoLandmarks: PreferenceKey {
    static var defaultValue: [String: CGRect] { [:] }

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    func todoLandmark(_ key: String) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: TodoLandmarks.self, value: [key: proxy.frame(in: .named("todo.board"))])
            }
        }
    }
}

struct TodoCircle: View {
    var checked = false
    var skipped = false

    var body: some View {
        ZStack {
            if checked {
                Circle().fill(skipped ? LedgerStyle.secondary : LedgerStyle.mint)
                Image(systemName: skipped ? "forward.end.fill" : "checkmark")
                    .font(.system(size: 12, weight: .bold)).foregroundStyle(LedgerStyle.onAccent)
            } else {
                Circle().stroke(LedgerStyle.secondary.opacity(0.65), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
            }
        }.frame(width: 22, height: 22).accessibilityHidden(true)
    }
}

struct TodoFlight: Identifiable {
    let id: String
    let item: TodoOccurrence
    let start: CGPoint
    let target: CGPoint?
    let reverse: Bool
    let skipped: Bool
    let began = Date()
}

// 圆形先填满、画勾，再沿上拱的二次曲线缩成进度点。反向只交换时间，不重放业务请求。
struct TodoFlightView: View {
    let flight: TodoFlight
    let depart: () -> Void
    let end: () -> Void

    var body: some View {
        TimelineView(.animation) { timeline in
            let time = max(0, timeline.date.timeIntervalSince(flight.began))
            let forward = min(time / 0.51, 1)
            let phase = flight.reverse ? 1 - forward : forward
            let movement = max(0, (phase - 0.27) / 0.73)
            let t = CGFloat(movement * movement * (3 - 2 * movement))
            let start = flight.start
            let target = flight.target ?? CGPoint(x: start.x + (flight.skipped ? 36 : 0), y: start.y)
            let arc = flight.target == nil ? 0 : min(56, abs(start.y - target.y) * 0.4)
            // 先沿纸面左侧离开，避免越过同列的其他勾选框。
            let bow = flight.target == nil ? 0 : min(22, abs(start.y - target.y) * 0.2)
            let x = start.x + (target.x - start.x) * t * t - 4 * t * (1 - t) * bow
            let y = start.y + (target.y - start.y) * t - 4 * t * (1 - t) * arc
            ZStack {
                Circle().fill(flight.skipped ? LedgerStyle.secondary : LedgerStyle.mint)
                    .scaleEffect(min(1, phase * 12))
                if flight.skipped {
                    Image(systemName: "forward.end.fill").font(.caption2).foregroundStyle(LedgerStyle.onAccent)
                } else {
                    Path { path in
                        path.move(to: CGPoint(x: 5.5, y: 11))
                        path.addLine(to: CGPoint(x: 9.5, y: 15))
                        path.addLine(to: CGPoint(x: 16.5, y: 7))
                    }
                    .trim(from: 0, to: min(1, max(0, (phase - 0.05) * 5)))
                    .stroke(LedgerStyle.onAccent, style: StrokeStyle(lineWidth: 2.1, lineCap: .round, lineJoin: .round))
                    .opacity(max(0, 1 - 1.7 * t))
                }
            }
            .frame(width: 22, height: 22)
            .scaleEffect(1 - t * 0.73)
            .opacity(flight.target == nil ? 1 - t : 1)
            .position(x: x, y: y)
        }
        .transaction { $0.animation = nil }
        .allowsHitTesting(false).accessibilityHidden(true)
        .task {
            do {
                try await Task.sleep(for: .milliseconds(210))
                depart()
                try await Task.sleep(for: .milliseconds(305))
                end()
            } catch { return }
        }
    }
}

// 今日总数较小时逐项填充，超过八项改为连续刻度。最后一段落位后合并并缩向右端。
struct TodoMeter: View {
    let total: Int
    let count: Int
    let skipped: Int
    let celebrate: Bool
    let showHistory: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var merged = false
    @State private var sealed = false
    @State private var nod = false

    private var complete: Bool { total > 0 && count == total }

    static func destination(_ rect: CGRect, index: Int, total: Int) -> CGPoint {
        let step = (rect.width + 5) / CGFloat(max(1, total))
        var x = rect.minX + (CGFloat(index) + 0.5) * step - 2.5
        if total > 8 { x = rect.minX + rect.width * CGFloat(index + 1) / CGFloat(total) }
        return CGPoint(x: min(rect.maxX, max(rect.minX, x)), y: rect.midY)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                if sealed {
                    Image("ReadingDeer").resizable().scaledToFit().frame(width: 52, height: 51)
                        .rotationEffect(.degrees(nod ? 7 : 0), anchor: .bottom)
                        .accessibilityHidden(true)
                        .transition(.ledgerCheck)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    if sealed {
                        Text("完成 \(count - skipped) 项 · 跳过 \(skipped) 项")
                            .font(.caption).foregroundStyle(LedgerStyle.secondary)
                    }
                }
                Spacer()
                if sealed {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(LedgerStyle.mint)
                        .font(.title2).transition(.ledgerCheck)
                } else {
                    Text("\(count) / \(total)").font(.subheadline.bold().monospacedDigit())
                        .foregroundStyle(LedgerStyle.mint).ledgerNumber(Decimal(count))
                        .accessibilityIdentifier("todo.progress")
                }
            }
            ZStack(alignment: .trailing) {
                if total <= 8 {
                    HStack(spacing: 5) {
                        ForEach(0..<total, id: \.self) { index in
                            Capsule().fill(LedgerStyle.well).overlay {
                                Capsule().fill(index < count - skipped ? LedgerStyle.mint : LedgerStyle.secondary)
                                    .scaleEffect(x: index < count ? 1 : 0)
                            }
                        }
                    }
                    .overlay {
                        Capsule().fill(skipped == 0 ? LedgerStyle.mint : LedgerStyle.secondary)
                            .opacity(merged ? 1 : 0)
                    }
                } else {
                    Capsule().fill(LedgerStyle.well)
                        .overlay(alignment: .leading) {
                            ZStack(alignment: .leading) {
                                Capsule().fill(LedgerStyle.secondary)
                                    .scaleEffect(x: CGFloat(count) / CGFloat(max(total, 1)), anchor: .leading)
                                Capsule().fill(LedgerStyle.mint)
                                    .scaleEffect(x: CGFloat(count - skipped) / CGFloat(max(total, 1)), anchor: .leading)
                            }
                        }
                }
            }
            .frame(height: 6)
            .ledgerMotion(.selection, value: count)
            .scaleEffect(x: sealed ? 0.02 : 1, anchor: .trailing)
            .opacity(sealed ? 0 : 1)
            .todoLandmark("meter")
            if sealed {
                Button("查看完成记录", action: showHistory).buttonStyle(.borderless)
                    .font(.subheadline.bold()).accessibilityIdentifier("todo.history")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .task(id: complete) {
            if reduced || !complete || !celebrate {
                withAnimation(LedgerMotion.change.animation(reduceMotion: reduced || complete)) {
                    merged = complete
                    sealed = complete
                    nod = false
                }
                return
            }
            do {
                try await Task.sleep(for: .milliseconds(165))
                withAnimation(.smooth(duration: 0.15)) { merged = true }
                try await Task.sleep(for: .milliseconds(150))
                withAnimation(.smooth(duration: 0.24)) { sealed = true }
                try await Task.sleep(for: .milliseconds(160))
                withAnimation(.smooth(duration: 0.14)) { nod = true }
                try await Task.sleep(for: .milliseconds(145))
                withAnimation(.smooth(duration: 0.16)) { nod = false }
            } catch { return }
        }
    }

    private var title: String {
        if sealed { return skipped == 0 ? "今天的待办全部完成" : "今天的待办已处理" }
        return skipped == 0 ? "今日进度" : "今日已处理"
    }
}

// 已确认的勾选原位展开成分类回执。记账与撤销由原有请求流程处理。
struct TodoBillMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var revealed = false
    let entry: Entry

    var body: some View {
        ZStack {
            if revealed || reduced {
                CategoryIcon(category: entry.category, expense: entry.expense)
                    .transition(.scale(scale: 0.52).combined(with: .opacity))
            } else {
                TodoCircle(checked: true).transition(.opacity)
            }
        }
        .frame(width: 42, height: 42)
        .onAppear {
            withAnimation(LedgerMotion.liquid.animation(reduceMotion: reduced)) { revealed = true }
        }
        .accessibilityHidden(true)
    }
}
