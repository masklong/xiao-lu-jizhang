import SwiftUI

private let jade = Color(red: 0.05, green: 0.47, blue: 0.39)
private let calendar = Calendar(identifier: .gregorian)
private let day: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
}()

private func money(_ cents: Int) -> String {
    (Decimal(cents) / 100).formatted(.currency(code: "CNY").locale(Locale(identifier: "zh_CN")))
}

@main
struct FamilyLedger: App {
    @StateObject private var store = Store()
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                if let session = store.session { Book(session: session) }
                else { Welcome() }
            }
            .reportErrors(store)
            .environmentObject(store)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .tint(jade)
        }
    }
}

private extension View {
    @MainActor func reportErrors(_ store: Store) -> some View {
        alert("操作未完成", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("好") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
}

private struct Welcome: View {
    @EnvironmentObject var store: Store
    @State private var joining = false
    @State private var address = ""
    @State private var name = ""
    @State private var code = ""
    var body: some View {
        Form {
            Section {
                Label("一起记录家里的每笔收支", systemImage: "house.fill").foregroundStyle(jade)
                Picker("方式", selection: $joining) {
                    Text("创建家庭").tag(false)
                    Text("加入家庭").tag(true)
                }.pickerStyle(.segmented)
                TextField("你的昵称", text: $name)
                if joining { TextField("家庭邀请码", text: $code).textInputAutocapitalization(.never).autocorrectionDisabled() }
            }
            Section("家庭服务器") {
                TextField("https://你的域名", text: $address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            Button {
                Task { await store.run { try await store.enter(address, name, joining ? code : nil) } }
            } label: {
                HStack {
                    Spacer()
                    if store.busy { ProgressView() } else { Text(joining ? "加入家庭" : "开启家庭账本").bold() }
                    Spacer()
                }
            }.disabled(store.busy || name.trimmed.isEmpty || address.trimmed.isEmpty || (joining && code.trimmed.isEmpty))
        }.navigationTitle("家庭小账")
    }
}

private struct Draft: Identifiable {
    let id = UUID()
    let entry: Entry?
    let date: Date
}

private struct Book: View {
    @EnvironmentObject var store: Store
    @Environment(\.scenePhase) var phase
    let session: Session
    @State private var month = Date()
    @State private var draft: Draft?
    @State private var removing: Entry?
    @State private var family = false
    @State private var leaving = false

    var body: some View {
        let key = String(day.string(from: month).prefix(7))
        let items = store.entries.filter { $0.date.hasPrefix(key) }.sorted { $0.date > $1.date }
        let spent = items.filter { $0.expense }.reduce(0) { $0 + $1.amount }
        let income = items.filter { !$0.expense }.reduce(0) { $0 + $1.amount }
        List {
            VStack(spacing: 16) {
                HStack {
                    shift(-1)
                    Spacer()
                    Text(key).font(.headline).monospacedDigit()
                    Spacer()
                    shift(1)
                }.buttonStyle(.borderless).tint(.white)
                VStack(spacing: 4) {
                    Text("本月支出").font(.subheadline)
                    Text(money(spent)).font(.largeTitle.bold())
                }
                HStack {
                    metric("收入", income)
                    Spacer()
                    metric("结余", income - spent)
                }
            }.foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.55)
                .padding(.vertical, 8).listRowBackground(LinearGradient(colors: [jade, Color(red: 0.03, green: 0.35, blue: 0.33)], startPoint: .topLeading, endPoint: .bottomTrailing))
            Section("收支明细 · 共 \(items.count) 笔") {
                if items.isEmpty {
                    ContentUnavailableView("这个月还没有记录", systemImage: "book.closed", description: Text("下拉刷新，或记下第一笔收支"))
                }
                ForEach(items) { item in
                    Button { draft = Draft(entry: item, date: month) } label: {
                        HStack {
                            Image(systemName: item.expense ? "arrow.up.right" : "arrow.down.left")
                                .foregroundStyle(item.expense ? Color.orange : jade)
                                .padding(9).background(.quaternary, in: Circle())
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.category).font(.headline)
                                Text([String(item.date.suffix(5)), item.author ?? "", item.note].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            Text((item.expense ? "−" : "+") + money(item.amount))
                                .monospacedDigit().foregroundStyle(item.expense ? Color.primary : jade)
                        }
                    }.buttonStyle(.plain).swipeActions(allowsFullSwipe: false) {
                        Button("删除", role: .destructive) { removing = item }
                    }
                }
            }
        }
        .navigationTitle("家庭小账")
        .toolbar {
            if store.busy { ProgressView() }
            Button("家庭信息", systemImage: "person.2.fill") { family = true }
        }
        .safeAreaInset(edge: .bottom) {
            Button { draft = Draft(entry: nil, date: key == day.string(from: Date()).prefix(7) ? Date() : month) } label: {
                Label("记一笔", systemImage: "plus").font(.headline).frame(maxWidth: .infinity).padding(6)
            }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).padding()
        }
        .task { await store.refresh() }
        .refreshable { await store.refresh() }
        .onChange(of: phase) { _, state in if state == .active && draft == nil { Task { await store.refresh() } } }
        .sheet(item: $draft) { value in Editor(value: value, month: $month).reportErrors(store) }
        .confirmationDialog("删除后全家都将看不到这笔记录", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { item in
            Button("确认删除", role: .destructive) { Task { await store.run { try await store.change(item, method: "DELETE") } } }
        }
        .sheet(isPresented: $family) {
            NavigationStack {
                Form {
                    Section("邀请码 · 仅分享给家人") {
                        Text(session.code).font(.headline.monospaced()).textSelection(.enabled)
                        ShareLink(item: "家庭小账 \(session.base.absoluteString) 邀请码 \(session.code)")
                    }
                    Button("退出此设备", role: .destructive) { leaving = true }.disabled(store.busy)
                }.navigationTitle("我的家庭").toolbar { Button("完成") { family = false } }
                .confirmationDialog("请先保存邀请码，再次加入需要使用", isPresented: $leaving, titleVisibility: .visible) {
                    Button("确认退出", role: .destructive) { family = false; store.leave() }
                }
            }.presentationDetents([.medium, .large])
        }
    }

    func shift(_ step: Int) -> some View {
        Button(step < 0 ? "上个月" : "下个月", systemImage: step < 0 ? "chevron.left" : "chevron.right") {
            if let next = calendar.date(byAdding: .month, value: step, to: month) { month = next }
        }.labelStyle(.iconOnly).buttonStyle(.borderless)
    }

    func metric(_ label: String, _ amount: Int) -> some View {
        VStack { Text(label).font(.caption); Text(money(amount)).font(.headline) }
    }
}

private struct Editor: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @Binding var month: Date
    @State private var expense: Bool
    @State private var amount: String
    @State private var category: String
    @State private var note: String
    @State private var date: Date
    let value: Draft
    private var categories: [String] {
        expense ? ["餐饮", "购物", "交通", "居家", "育儿", "医疗", "娱乐", "其他"] : ["工资", "奖金", "红包", "其他"]
    }

    init(value: Draft, month: Binding<Date>) {
        self.value = value
        _month = month
        let item = value.entry
        _expense = State(initialValue: item?.expense ?? true)
        _amount = State(initialValue: item.map { String(format: "%lld.%02lld", Int64($0.amount / 100), Int64($0.amount % 100)) } ?? "")
        _category = State(initialValue: item?.category ?? "餐饮")
        _note = State(initialValue: item?.note ?? "")
        _date = State(initialValue: item.flatMap { day.date(from: $0.date) } ?? value.date)
    }

    private var cents: Int? {
        let normalized = amount.replacingOccurrences(of: ",", with: ".")
        guard normalized.range(of: #"^[0-9]{1,10}(\.[0-9]{0,2})?$"#, options: .regularExpression) != nil,
              let number = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")), number > 0 else { return nil }
        return NSDecimalNumber(decimal: number * 100).intValue
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("收支", selection: $expense) {
                    Text("支出").tag(true)
                    Text("收入").tag(false)
                }.pickerStyle(.segmented).onChange(of: expense) { _, _ in category = categories[0] }
                Section("金额（元）") {
                    TextField("0.00", text: $amount).keyboardType(.decimalPad).font(.largeTitle.bold())
                }
                Section {
                    Picker("分类", selection: $category) {
                        ForEach(categories.contains(category) ? categories : categories + [category], id: \.self) { Text($0) }
                    }
                    DatePicker("日期", selection: $date, displayedComponents: .date)
                    TextField("备注（选填）", text: $note, axis: .vertical)
                }
            }
            .navigationTitle(value.entry == nil ? "记一笔" : "编辑记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(cents == nil || note.count > 500)
                }
            }
            .disabled(store.busy)
            .interactiveDismissDisabled(store.busy)
        }
    }

    private func save() {
        guard let cents else { return }
        let item = Entry(id: value.entry?.id ?? value.id.uuidString.lowercased(), amount: cents,
                         kind: expense ? "expense" : "income", category: category,
                         date: day.string(from: date), note: note.trimmed, author: nil)
        Task {
            await store.run {
                try await store.change(item, method: value.entry == nil ? "POST" : "PUT")
                month = date
                dismiss()
            }
        }
    }
}
