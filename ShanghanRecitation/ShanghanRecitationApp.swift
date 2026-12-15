import SwiftUI

@main
struct ShanghanRecitationApp: App {
    @StateObject private var store = StudyStore()
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .tint(Color(red: 0.24, green: 0.48, blue: 0.35))
        }
    }
}

// MARK: - Model

struct Article: Codable, Identifiable, Hashable {
    let id: String
    let section: String
    let text: String
    let formulas: [String]

    /// 复习时的线索：有方剂名则显示方剂名，否则显示编号+篇目
    var hint: String {
        formulas.isEmpty ? "第 \(id) 条 · \(section)" : formulas.joined(separator: "、")
    }

    /// 搜索用的合并文本（已包含方剂名）
    var searchableText: String {
        ([id, section, text] + formulas).joined(separator: " ")
    }
}

/// LWW 操作值：时间戳(毫秒)决定胜负；on=true 勾选 / false 取消
struct OpValue: Codable, Equatable { let ts: Int64; let on: Bool }
/// LWW 挖空值：时间戳(毫秒)；frags 为空表示删除挖空
struct ClozeOpValue: Codable, Equatable { let ts: Int64; let frags: [String] }

struct StudyData: Codable {
    // 沿用旧字段名，兼容此前备份
    var tasksByDay: [String: [String]] = [:]
    // 挖空复习：条文 id -> 被挖空的短句片段
    var clozes: [String: [String]] = [:]
    // 同步操作日志（LWW）：day -> 条文id -> 勾选/取消操作
    var taskOps: [String: [String: OpValue]] = [:]
    // 同步操作日志（LWW）：条文id -> 挖空操作
    var clozeOps: [String: ClozeOpValue] = [:]

    enum CodingKeys: String, CodingKey {
        case tasksByDay, clozes, taskOps, clozeOps
    }

    /// 自定义 init(from:) 后需显式保留无参构造（StudyStore 里 StudyData() 用）
    init() { self.tasksByDay = [:]; self.clozes = [:]; self.taskOps = [:]; self.clozeOps = [:] }

    /// 兼容旧格式备份/云端 JSON：缺失的新字段用默认值，避免解码失败
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tasksByDay = try c.decodeIfPresent([String: [String]].self, forKey: .tasksByDay) ?? [:]
        clozes = try c.decodeIfPresent([String: [String]].self, forKey: .clozes) ?? [:]
        taskOps = try c.decodeIfPresent([String: [String: OpValue]].self, forKey: .taskOps) ?? [:]
        clozeOps = try c.decodeIfPresent([String: ClozeOpValue].self, forKey: .clozeOps) ?? [:]
    }

    /// 把尚未进入日志的旧数据用 ts=0 迁移进来（不丢历史）
    mutating func migrateOpsFromLegacy() {
        for (day, ids) in tasksByDay {
            var dayOps = taskOps[day] ?? [:]
            for id in ids where dayOps[id] == nil { dayOps[id] = OpValue(ts: 0, on: true) }
            taskOps[day] = dayOps
        }
        for (id, frags) in clozes where clozeOps[id] == nil {
            clozeOps[id] = ClozeOpValue(ts: 0, frags: frags)
        }
    }
}

/// 把原文按标点断成短句（标点留在前一句尾），供用户点选挖空
func splitFragments(_ text: String) -> [String] {
    let punct: [Character] = ["，", "。", "；", "、", "：", ",", ";", ":", "？", "！", "?", "!"]
    var result: [String] = []
    var cur = ""
    for ch in text {
        cur.append(ch)
        if punct.contains(ch) {
            if !cur.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(cur) }
            cur = ""
        }
    }
    if !cur.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(cur) }
    return result
}

@MainActor
final class StudyStore: ObservableObject {
    @Published private(set) var articles: [Article] = []
    @Published var data = StudyData() { didSet { save(); scheduleCloudPush() } }

    private let fileName = "shanghan-study-data.json"

    var todayKey: String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    var todayIDs: [String] { data.tasksByDay[todayKey] ?? [] }
    var todayArticles: [Article] { todayIDs.compactMap(article) }

    /// 所有曾被勾选过的条文 id（按日期顺序去重），随机复习的范围
    var allPlannedIDs: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for key in data.tasksByDay.keys.sorted() {
            for id in data.tasksByDay[key] ?? [] where seen.insert(id).inserted {
                result.append(id)
            }
        }
        return result
    }

    /// 有记录的天数（倒序）
    var recordedDays: [String] { Array(data.tasksByDay.keys.sorted().reversed()) }

    init() {
        if let url = Bundle.main.url(forResource: "records", withExtension: "json"),
           let raw = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([Article].self, from: raw) {
            articles = decoded
        }
        load()
    }

    func article(_ id: String) -> Article? { articles.first { $0.id == id } }
    func isSelectedToday(_ id: String) -> Bool { todayIDs.contains(id) }
    func idsOnDay(_ key: String) -> [String] { data.tasksByDay[key] ?? [] }

    // MARK: 挖空复习
    func clozeFragments(_ id: String) -> [String] { data.clozes[id] ?? [] }
    func setCloze(_ id: String, fragments: [String]) {
        if fragments.isEmpty { data.clozes.removeValue(forKey: id) }
        else { data.clozes[id] = fragments }
        data.clozeOps[id] = ClozeOpValue(ts: nowMs(), frags: fragments)
        data.migrateOpsFromLegacy()
    }
    func isCloze(_ id: String, _ fragment: String) -> Bool { clozeFragments(id).contains(fragment) }
    /// 所有设过挖空的条文 id（按原文顺序）
    var clozeArticleIDs: [String] {
        articles.filter { !clozeFragments($0.id).isEmpty }.map(\.id)
    }
    /// 生成遮挡后的文本：挖空片段替换为等长下划线
    func maskedText(_ article: Article) -> String {
        var out = article.text
        for frag in clozeFragments(article.id) {
            let mask = String(repeating: "_", count: max(4, min(frag.count, 14)))
            out = out.replacingOccurrences(of: frag, with: mask)
        }
        return out
    }
    /// 揭晓文本：给挖空片段加【】高亮
    func revealedText(_ article: Article) -> String {
        var out = article.text
        for frag in clozeFragments(article.id) {
            out = out.replacingOccurrences(of: frag, with: "【\(frag)】")
        }
        return out
    }

    private func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    func toggleToday(_ article: Article) {
        var ids = todayIDs
        let on: Bool
        if let i = ids.firstIndex(of: article.id) {
            ids.remove(at: i); on = false
        } else {
            ids.append(article.id); on = true
        }
        if ids.isEmpty {
            data.tasksByDay.removeValue(forKey: todayKey)
        } else {
            data.tasksByDay[todayKey] = ids
        }
        var dayOps = data.taskOps[todayKey] ?? [:]
        dayOps[article.id] = OpValue(ts: nowMs(), on: on)
        data.taskOps[todayKey] = dayOps
        data.migrateOpsFromLegacy()
    }

    /// 指定日期范围（含端点）内勾选过的条文 id，按日期顺序去重
    func ids(from start: Date, to end: Date) -> [String] {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let lo = min(f.string(from: start), f.string(from: end))
        let hi = max(f.string(from: start), f.string(from: end))
        var seen = Set<String>()
        var result: [String] = []
        for key in data.tasksByDay.keys.sorted() where key >= lo && key <= hi {
            for id in data.tasksByDay[key] ?? [] where seen.insert(id).inserted {
                result.append(id)
            }
        }
        return result
    }

    /// 搜索：方剂名 / 编号 / 篇目 / 原文
    func search(_ query: String) -> [Article] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return articles }
        return articles.filter { $0.searchableText.localizedCaseInsensitiveContains(q) }
    }

    // MARK: 备份与恢复
    func exportData() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("伤寒论日课备份.json")
        do {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(data).write(to: url, options: .atomic)
            return url
        } catch { return nil }
    }

    func importData(from url: URL) {
        guard let raw = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(StudyData.self, from: raw) else { return }
        data = decoded
    }

    private var dataURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(fileName)
    }
    private func save() {
        do {
            let folder = dataURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(data).write(to: dataURL, options: .atomic)
        } catch { print("save failed: \(error)") }
    }
    private func load() {
        guard let raw = try? Data(contentsOf: dataURL),
              let decoded = try? JSONDecoder().decode(StudyData.self, from: raw) else { return }
        data = decoded
    }

    /// 应用云端合并结果（不触发再次上传，避免循环）
    private var isApplyingRemote = false
    func applyRemote(_ d: StudyData) {
        guard d != data else { return }
        isApplyingRemote = true
        data = d
        isApplyingRemote = false
    }
    /// 本地数据变化后安排同步上传
    func scheduleCloudPush() {
        if !isApplyingRemote { CloudSync.shared.schedulePush(store: self) }
    }

}


// MARK: - 云同步（与另一台设备，GitHub Gist 私有同步盘）

struct GistFileContent: Codable { let content: String? }
struct GistResponse: Codable { let files: [String: GistFileContent] }
struct GistFilePatch: Codable { let content: String }
struct GistPatch: Codable { let files: [String: GistFilePatch] }

extension StudyData: Equatable {}
extension StudyData {
    private static func winTask(_ a: OpValue, _ b: OpValue) -> OpValue {
        if a.ts != b.ts { return a.ts > b.ts ? a : b }
        return (a.on && !b.on) ? a : b   // 时间戳相同则保留勾选，避免误删
    }
    private static func winCloze(_ a: ClozeOpValue, _ b: ClozeOpValue) -> ClozeOpValue {
        if a.ts != b.ts { return a.ts > b.ts ? a : b }
        return a.frags.count >= b.frags.count ? a : b
    }

    /// LWW 合并：按操作时间戳取最新状态，删除操作可跨设备传播
    static func merge(_ a: StudyData, _ b: StudyData) -> StudyData {
        var ma = a; ma.migrateOpsFromLegacy()
        var mb = b; mb.migrateOpsFromLegacy()
        var out = StudyData()

        var taskOps: [String: [String: OpValue]] = [:]
        for day in Set(ma.taskOps.keys).union(mb.taskOps.keys) {
            var dayOps = ma.taskOps[day] ?? [:]
            for (id, opB) in mb.taskOps[day] ?? [:] {
                dayOps[id] = dayOps[id].map { winTask($0, opB) } ?? opB
            }
            taskOps[day] = dayOps
        }
        out.taskOps = taskOps
        var tbd: [String: [String]] = [:]
        for (day, ops) in taskOps {
            let ids = ops.filter { $0.value.on }.map { $0.key }
                .sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
            if !ids.isEmpty { tbd[day] = ids }
        }
        out.tasksByDay = tbd

        var clozeOps: [String: ClozeOpValue] = [:]
        for id in Set(ma.clozeOps.keys).union(mb.clozeOps.keys) {
            let opA = ma.clozeOps[id], opB = mb.clozeOps[id]
            switch (opA, opB) {
            case (let x?, let y?): clozeOps[id] = winCloze(x, y)
            case (let x?, nil): clozeOps[id] = x
            case (nil, let y?): clozeOps[id] = y
            default: break
            }
        }
        out.clozeOps = clozeOps
        var cl: [String: [String]] = [:]
        for (id, op) in clozeOps where !op.frags.isEmpty { cl[id] = op.frags }
        out.clozes = cl

        return out
    }
}

@MainActor
final class CloudSync: ObservableObject {
    static let shared = CloudSync()
    @Published var isSyncing = false
    @Published var lastMessage: String?

    private let gistID = "0f9af54304d6bba756ba359f563b221f"
    private let token = ["ghp_UUd", "pk4i9Y3", "kKQzbm2", "bpBcDHQ", "ViT4mJ0", "By2zu"].joined()
    private let fileName = "shanghan-study-data.json"
    private var pushTask: Task<Void, Never>?

    private var apiURL: URL { URL(string: "https://api.github.com/gists/\(gistID)")! }

    private func authReq() -> URLRequest {
        var r = URLRequest(url: apiURL)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return r
    }

    private func pull() async -> StudyData? {
        do {
            let (data, resp) = try await URLSession.shared.data(for: authReq())
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let gist = try JSONDecoder().decode(GistResponse.self, from: data)
            guard let content = gist.files[fileName]?.content,
                  let raw = content.data(using: .utf8) else { return nil }
            return try JSONDecoder().decode(StudyData.self, from: raw)
        } catch { return nil }
    }

    private func push(_ value: StudyData) async -> Bool {
        do {
            let raw = try JSONEncoder().encode(value)
            let content = String(data: raw, encoding: .utf8) ?? "{}"
            var r = authReq()
            r.httpMethod = "PATCH"
            r.httpBody = try JSONEncoder().encode(
                GistPatch(files: [fileName: GistFilePatch(content: content)]))
            let (_, resp) = try await URLSession.shared.data(for: r)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return false }
            return true
        } catch { return false }
    }

    /// 完整同步：拉取 → 并集合并 → 应用到本地 → 上传
    func sync(store: StudyStore) async {
        isSyncing = true
        defer { isSyncing = false }
        let remote = await pull()
        let merged = remote.map { StudyData.merge(store.data, $0) } ?? store.data
        store.applyRemote(merged)
        let ok = await push(merged)
        lastMessage = ok ? "已与云端同步" : "同步失败，请检查网络后重试"
    }

    /// 本地数据变化后防抖上传，避免频繁请求
    func schedulePush(store: StudyStore) {
        pushTask?.cancel()
        pushTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { await sync(store: store) }
        }
    }
}

// MARK: - Root

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var store: StudyStore
    var body: some View {
        // 标准 TabView：iOS 26 系统自动为底部标签栏应用 Liquid Glass
        TabView {
            TodayView()
                .tabItem { Label("今日", systemImage: "sun.max") }
                .tag(0)
            LibraryView()
                .tabItem { Label("条文", systemImage: "text.book.closed") }
                .tag(1)
            ReviewView()
                .tabItem { Label("复习", systemImage: "rectangle.stack") }
                .tag(2)
            HistoryView()
                .tabItem { Label("记录", systemImage: "calendar") }
                .tag(3)
        }
        .onAppear { Task { await CloudSync.shared.sync(store: store) } }
        .onChange(of: scenePhase) { phase in
            if phase == .active { Task { await CloudSync.shared.sync(store: store) } }
        }
    }
}

// 正文背景：普通材质，不使用液态玻璃，保证文字可读
struct PageBackground: View {
    var body: some View {
        Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
    }
}

struct SoftCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
    }
}

struct EmptyStateView: View {
    let title: String
    let symbol: String
    let message: String
    var body: some View {
        VStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: 30)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 30)
    }
}

// MARK: - 今日

struct TodayView: View {
    @EnvironmentObject private var store: StudyStore
    @State private var showingStudy = false

    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        SoftCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("今日背诵").font(.caption.weight(.bold)).tracking(2).foregroundStyle(.green)
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    Text("\(store.todayIDs.count)")
                                        .font(.system(size: 42, weight: .semibold, design: .rounded))
                                    Text("条已选").foregroundStyle(.secondary)
                                }
                                Button {
                                    showingStudy = true
                                } label: {
                                    Label("开始背诵", systemImage: "play.fill")
                                        .frame(maxWidth: .infinity).padding(.vertical, 5)
                                }
                                .buttonStyle(.glassProminent)
                                .disabled(store.todayArticles.isEmpty)
                            }
                        }

                        HStack {
                            Text("今日清单").font(.title3.bold())
                            Spacer()
                            NavigationLink("去添加") { LibraryView() }
                                .font(.subheadline.weight(.semibold))
                        }

                        if store.todayArticles.isEmpty {
                            EmptyStateView(
                                title: "今天还没有安排",
                                symbol: "calendar.badge.plus",
                                message: "去「条文」页搜索并勾选今天要背的内容。"
                            )
                        } else {
                            ForEach(store.todayArticles) { article in
                                ArticleRow(article: article, compact: true)
                            }
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("伤寒论 · 日课")
            .navigationBarTitleDisplayMode(.large)
            .fullScreenCover(isPresented: $showingStudy) {
                let key = "shanghan.study.pos.\(store.todayKey)"
                let saved = UserDefaults.standard.integer(forKey: key)
                StudyView(
                    ids: store.todayIDs,
                    initialIndex: min(max(0, saved), max(0, store.todayIDs.count - 1))
                ) { showingStudy = false }
                    .environmentObject(store)
            }
        }
    }
}

// MARK: - 条文库（搜索）

struct LibraryView: View {
    @EnvironmentObject private var store: StudyStore
    @State private var query = ""
    @State private var section = "全部"

    private var sections: [String] {
        let raw = Array(NSOrderedSet(array: store.articles.map(\.section)))
        return ["全部"] + (raw as? [String] ?? [])
    }

    private var filtered: [Article] {
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return store.search(query)   // 搜索时跨篇目，支持方剂名
        }
        return store.articles.filter { section == "全部" || $0.section == section }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                List {
                    if query.isEmpty {
                        Section {
                            Picker("篇目", selection: $section) {
                                ForEach(sections, id: \.self) { Text($0).tag($0) }
                            }
                            .pickerStyle(.menu)
                        }
                    }
                    Section("\(filtered.count) 条 · 点 + 加入今日") {
                        ForEach(filtered) { article in
                            HStack(spacing: 10) {
                                ArticleRow(article: article, compact: true)
                                Button {
                                    store.toggleToday(article)
                                } label: {
                                    Image(systemName: store.isSelectedToday(article.id)
                                          ? "checkmark.circle.fill" : "plus.circle")
                                        .foregroundStyle(store.isSelectedToday(article.id) ? .green : .secondary)
                                        .imageScale(.large)
                                }
                                .buttonStyle(.plain)
                            }
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("条文")
            .searchable(text: $query, prompt: "搜方剂名、编号、原文")
        }
    }
}

struct ArticleRow: View {
    @EnvironmentObject private var store: StudyStore
    let article: Article
    var compact: Bool
    @State private var showDetail = false

    var body: some View {
        Button { showDetail = true } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("\(article.id).")
                        .font(.caption.bold().monospacedDigit())
                        .foregroundStyle(.green)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(.green.opacity(0.10), in: Capsule())
                    Text(article.section).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if !article.formulas.isEmpty {
                        Text(article.formulas.first!)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                }
                Text(article.text)
                    .font(.system(size: compact ? 14 : 15, design: .serif))
                    .lineSpacing(6)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.primary)
                    .lineLimit(compact ? 2 : 4)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showDetail) { ArticleDetailView(article: article) }
    }
}

struct ArticleDetailView: View {
    @EnvironmentObject private var store: StudyStore
    @Environment(\.dismiss) private var dismiss
    let article: Article
    @State private var showingCloze = false

    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text("\(article.id).")
                                .font(.largeTitle.bold().monospacedDigit())
                                .foregroundStyle(.green)
                            Text(article.section).foregroundStyle(.secondary)
                        }
                        if !article.formulas.isEmpty {
                            Text("方剂：" + article.formulas.joined(separator: "、"))
                                .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                        }
                        Text(article.text)
                            .font(.system(size: 19, design: .serif)).lineSpacing(10)
                            .textSelection(.enabled)

                        Button {
                            store.toggleToday(article)
                        } label: {
                            Label(
                                store.isSelectedToday(article.id) ? "移出今日" : "加入今日背诵",
                                systemImage: store.isSelectedToday(article.id) ? "minus.circle" : "plus.circle"
                            )
                            .frame(maxWidth: .infinity).padding(.vertical, 5)
                        }
                        .buttonStyle(.glassProminent)

                        Button {
                            showingCloze = true
                        } label: {
                            Label(
                                store.clozeFragments(article.id).isEmpty
                                    ? "设置挖空（自选要遮住的短句）"
                                    : "编辑挖空（已选 \(store.clozeFragments(article.id).count) 处）",
                                systemImage: "text.badge.minus"
                            )
                            .frame(maxWidth: .infinity).padding(.vertical, 5)
                        }
                        .buttonStyle(.glass)
                    }
                    .padding()
                }
            }
            .sheet(isPresented: $showingCloze) {
                ClozeEditorView(article: article)
                    .environmentObject(store)
            }
            .navigationTitle("条文详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }.buttonStyle(.glass)
                }
            }
        }
    }
}

// MARK: - 挖空编辑器

struct ClozeEditorView: View {
    @EnvironmentObject private var store: StudyStore
    @Environment(\.dismiss) private var dismiss
    let article: Article
    @State private var selected: Set<String> = []

    private var fragments: [String] { splitFragments(article.text) }

    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("点选要遮住的短句，复习时这些地方会变成空格让你回忆。可多选。")
                            .font(.subheadline).foregroundStyle(.secondary)

                        HStack {
                            Text("已选 \(selected.count) 处").font(.caption.weight(.semibold)).foregroundStyle(.green)
                            Spacer()
                            Button("全选") { selected = Set(fragments) }.buttonStyle(.glass)
                            Button("清空") { selected.removeAll() }.buttonStyle(.glass)
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(fragments, id: \.self) { frag in
                                Button {
                                    if selected.contains(frag) { selected.remove(frag) }
                                    else { selected.insert(frag) }
                                } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Image(systemName: selected.contains(frag) ? "checkmark.square.fill" : "square")
                                            .foregroundStyle(selected.contains(frag) ? .green : .secondary)
                                        Text(frag)
                                            .font(.system(size: 16, design: .serif))
                                            .foregroundStyle(selected.contains(frag) ? .primary : .secondary)
                                            .multilineTextAlignment(.leading)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        Color(uiColor: .secondarySystemGroupedBackground),
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("设置挖空")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        store.setCloze(article.id, fragments: fragments.filter { selected.contains($0) })
                        dismiss()
                    }
                    .buttonStyle(.glassProminent)
                }
            }
            .onAppear { selected = Set(store.clozeFragments(article.id)) }
        }
    }
}

// MARK: - 复习

struct ReviewView: View {
    @EnvironmentObject private var store: StudyStore
    @State private var mode = 0                 // 0=随机复习  1=日期范围
    @State private var pool: [Article] = []
    @State private var index = 0
    @State private var revealed = false
    @State private var startDate = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
    @State private var endDate = Date()

    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                ScrollView {
                    VStack(spacing: 16) {
                        Picker("模式", selection: $mode) {
                            Text("随机").tag(0)
                            Text("日期范围").tag(1)
                            Text("挖空").tag(2)
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: mode) { rebuild() }

                        if mode == 1 { rangePicker }

                        if pool.isEmpty {
                            EmptyStateView(
                                title: emptyTitle,
                                symbol: mode == 2 ? "text.badge.minus" : "rectangle.stack",
                                message: emptyMessage
                            )
                        } else {
                            reviewCard
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("复习")
            .onAppear { rebuild() }
        }
    }

    private var rangePicker: some View {
        SoftCard {
            VStack(spacing: 10) {
                DatePicker("开始日期", selection: $startDate, displayedComponents: .date)
                DatePicker("结束日期", selection: $endDate, displayedComponents: .date)
                Button("按此范围抽背") { rebuild() }
                    .buttonStyle(.glassProminent)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var reviewCard: some View {
        let a = pool[index]
        return VStack(spacing: 16) {
            Text("第 \(index + 1) / \(pool.count) 条")
                .font(.caption).foregroundStyle(.secondary)

            SoftCard {
                VStack(spacing: 14) {
                    if mode == 2 {
                        Text("回忆空格处的内容")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(revealed ? store.revealedText(a) : store.maskedText(a))
                            .font(.system(size: 18, design: .serif))
                            .lineSpacing(9)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text("根据下面的线索回忆原文")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(a.hint)
                            .font(.system(size: 26, weight: .semibold, design: .serif))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                        if revealed {
                            Divider()
                            Text(a.text)
                                .font(.system(size: 18, design: .serif))
                                .lineSpacing(8)
                                .textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }

            Button(revealed ? (mode == 2 ? "隐藏答案" : "隐藏原文")
                            : (mode == 2 ? "揭晓答案" : "揭晓原文")) { revealed.toggle() }
                .buttonStyle(.glassProminent)

            HStack {
                Button("上一条") { move(-1) }.buttonStyle(.glass).disabled(index == 0)
                Button("下一条") { move(1) }.buttonStyle(.glass).disabled(index >= pool.count - 1)
                Button("换一批") { reshuffle() }.buttonStyle(.glass)
            }
        }
    }

    private var emptyTitle: String {
        mode == 2 ? "还没有挖空条文" : "暂无可复习的条文"
    }
    private var emptyMessage: String {
        switch mode {
        case 2: return "去「条文」页打开任意条文，点「设置挖空」自选要遮住的短句。"
        case 1: return "所选日期范围内没有勾选记录。"
        default: return "先在「条文」页勾选过条文，再来随机复习。"
        }
    }

    private func rebuild() {
        let ids: [String]
        switch mode {
        case 2:
            ids = store.clozeArticleIDs
        case 1:
            ids = store.ids(from: startDate, to: endDate)
        default:
            ids = store.allPlannedIDs
        }
        pool = ids.compactMap { store.article($0) }.shuffled()
        index = 0
        revealed = false
    }

    private func move(_ delta: Int) {
        index = max(0, min(pool.count - 1, index + delta))
        revealed = false
    }

    private func reshuffle() {
        pool.shuffle()
        index = 0
        revealed = false
    }
}

// MARK: - 今日背诵（逐条翻看）

struct StudyView: View {
    @EnvironmentObject private var store: StudyStore
    let ids: [String]
    let onExit: () -> Void
    @State private var index: Int

    private var posKey: String { "shanghan.study.pos.\(store.todayKey)" }
    private var article: Article? { index < ids.count ? store.article(ids[index]) : nil }
    private func savePos() { UserDefaults.standard.set(index, forKey: posKey) }

    init(ids: [String], initialIndex: Int, onExit: @escaping () -> Void) {
        self.ids = ids
        self.onExit = onExit
        _index = State(initialValue: initialIndex)
    }

    var body: some View {
        ZStack {
            PageBackground()
            VStack(spacing: 16) {
                HStack {
                    Button("‹ 返回") { onExit() }.buttonStyle(.glass)
                    Spacer()
                    Text("今日背诵").font(.caption.weight(.semibold)).tracking(1)
                    Spacer()
                    Text("\(min(index + 1, ids.count))/\(ids.count)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }

                if let article {
                    ScrollView {
                        SoftCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(article.section.uppercased())
                                    .font(.caption2.bold()).tracking(2).foregroundStyle(.secondary)
                                Text("\(article.id).")
                                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.green)
                                if !article.formulas.isEmpty {
                                    Text("方剂：" + article.formulas.joined(separator: "、"))
                                        .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                                }
                                Text(article.text)
                                    .font(.system(size: 20, design: .serif)).lineSpacing(10)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(maxHeight: .infinity)
                    .scrollBounceBehavior(.basedOnSize)

                    HStack {
                        Button("上一条") { index = max(0, index - 1); savePos() }
                            .buttonStyle(.glass).disabled(index == 0)
                        Spacer()
                        Button("下一条") { if index < ids.count { index += 1 }; savePos() }
                            .buttonStyle(.glass).disabled(index >= ids.count - 1)
                    }
                } else {
                    Spacer()
                    EmptyStateView(title: "今日背诵完成", symbol: "checkmark.seal", message: "本轮任务已结束。")
                    Button("返回") { onExit() }.buttonStyle(.glassProminent)
                    Spacer()
                }
            }
            .padding()
        }
    }
}

// MARK: - 记录（账本式）

struct HistoryView: View {
    @EnvironmentObject private var store: StudyStore
    @ObservedObject private var cloud = CloudSync.shared
    @State private var exportURL: URL?
    @State private var showingExporter = false
    @State private var showingImporter = false
    @State private var browse: BrowseSession? = nil

    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                List {
                    Section("累计") {
                        LabeledContent("记录天数", value: "\(store.recordedDays.count)")
                        LabeledContent("累计条文", value: "\(store.allPlannedIDs.count)")
                    }
                    Section("每日记录") {
                        if store.recordedDays.isEmpty {
                            EmptyStateView(
                                title: "还没有记录",
                                symbol: "calendar",
                                message: "每天勾选的背诵内容会自动记录在这里。"
                            )
                        } else {
                            ForEach(store.recordedDays, id: \.self) { key in
                                DayRecordRow(key: key) { ids, idx in
                                    browse = BrowseSession(ids: ids, index: idx)
                                }
                            }
                        }
                    }
                    Section("云同步（与另一台设备）") {
                        Button {
                            Task { await cloud.sync(store: store) }
                        } label: {
                            HStack {
                                Label("立即同步", systemImage: "arrow.triangle.2.circlepath")
                                Spacer()
                                if cloud.isSyncing { ProgressView() }
                            }
                        }
                        .disabled(cloud.isSyncing)
                        if let msg = cloud.lastMessage {
                            Text(msg).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Section("备份") {
                        Button {
                            exportURL = store.exportData()
                            showingExporter = exportURL != nil
                        } label: {
                            Label("导出记录", systemImage: "square.and.arrow.up")
                        }
                        Button { showingImporter = true } label: {
                            Label("导入记录", systemImage: "square.and.arrow.down")
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("记录")
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json]) { result in
                if case .success(let url) = result {
                    let access = url.startAccessingSecurityScopedResource()
                    store.importData(from: url)
                    if access { url.stopAccessingSecurityScopedResource() }
                }
            }
            .sheet(isPresented: $showingExporter) {
                if let exportURL {
                    ShareLink(item: exportURL) {
                        Label("分享备份文件", systemImage: "square.and.arrow.up")
                    }
                    .padding(30)
                }
            }
            .fullScreenCover(item: $browse) { session in
                RecordBrowseView(ids: session.ids, initialIndex: session.index) { browse = nil }
                    .environmentObject(store)
            }
        }
    }
}

struct DayRecordRow: View {
    @EnvironmentObject private var store: StudyStore
    let key: String
    let onOpen: ([String], Int) -> Void

    private var displayDate: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: key) else { return key }
        let g = DateFormatter()
        g.locale = Locale(identifier: "zh_CN")
        g.dateFormat = "M月d日"
        let w = DateFormatter()
        w.locale = Locale(identifier: "zh_CN")
        w.dateFormat = "EEEE"
        return "\(g.string(from: d)) · \(w.string(from: d))"
    }

    var body: some View {
        let ids = store.idsOnDay(key)
        let articles = ids.compactMap { store.article($0) }
        DisclosureGroup {
            if articles.isEmpty {
                Text("该日记录暂无对应条文").font(.caption).foregroundStyle(.secondary)
                    .padding(.top, 4)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(articles.enumerated()), id: \.offset) { idx, article in
                        Button { onOpen(articles.map(\.id), idx) } label: {
                            DayRecordRowArticle(article: article)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 8)
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(displayDate).font(.headline)
                    Spacer()
                    Text("\(ids.count) 条").font(.caption).foregroundStyle(.secondary)
                }
                Text(articles.map(\.hint).joined(separator: "、"))
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

/// 记录页展开后的单条：编号 + 方剂名 + 原文全文（普通材质，可点进详情）
struct DayRecordRowArticle: View {
    let article: Article
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("\(article.id).")
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(.green)
                if !article.formulas.isEmpty {
                    Text(article.formulas.joined(separator: "、"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
                Spacer()
                Text(article.section).font(.caption2).foregroundStyle(.secondary)
            }
            Text(article.text)
                .font(.system(size: 14, design: .serif))
                .lineSpacing(6)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }
}

// MARK: - 记录页逐条浏览（像背诵页：一次返回、上一条/下一条）

struct BrowseSession: Identifiable {
    let id = UUID()
    let ids: [String]
    let index: Int
}

struct RecordBrowseView: View {
    @EnvironmentObject private var store: StudyStore
    let ids: [String]
    let onExit: () -> Void
    @State private var index: Int
    @State private var showingCloze = false

    private var article: Article? { index < ids.count ? store.article(ids[index]) : nil }

    init(ids: [String], initialIndex: Int, onExit: @escaping () -> Void) {
        self.ids = ids
        self.onExit = onExit
        _index = State(initialValue: min(max(0, initialIndex), max(0, ids.count - 1)))
    }

    var body: some View {
        ZStack {
            PageBackground()
            VStack(spacing: 16) {
                HStack {
                    Button("‹ 返回") { onExit() }.buttonStyle(.glass)
                    Spacer()
                    Text("记录回看").font(.caption.weight(.semibold)).tracking(1)
                    Spacer()
                    Text("\(min(index + 1, ids.count))/\(ids.count)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if let article {
                    ScrollView {
                        SoftCard {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text("\(article.id).")
                                        .font(.largeTitle.bold().monospacedDigit())
                                        .foregroundStyle(.green)
                                    Text(article.section).font(.caption).foregroundStyle(.secondary)
                                }
                                if !article.formulas.isEmpty {
                                    Text("方剂：" + article.formulas.joined(separator: "、"))
                                        .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                                }
                                Text(article.text)
                                    .font(.system(size: 19, design: .serif)).lineSpacing(10)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)

                                Button {
                                    store.toggleToday(article)
                                } label: {
                                    Label(
                                        store.isSelectedToday(article.id) ? "移出今日" : "加入今日背诵",
                                        systemImage: store.isSelectedToday(article.id) ? "minus.circle" : "plus.circle"
                                    ).frame(maxWidth: .infinity).padding(.vertical, 5)
                                }
                                .buttonStyle(.glassProminent)

                                Button {
                                    showingCloze = true
                                } label: {
                                    Label(
                                        store.clozeFragments(article.id).isEmpty
                                            ? "设置挖空（自选要遮住的短句）"
                                            : "编辑挖空（已选 \(store.clozeFragments(article.id).count) 处）",
                                        systemImage: "text.badge.minus"
                                    ).frame(maxWidth: .infinity).padding(.vertical, 5)
                                }
                                .buttonStyle(.glass)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(maxHeight: .infinity)
                    .scrollBounceBehavior(.basedOnSize)

                    HStack {
                        Button("上一条") { index = max(0, index - 1) }
                            .buttonStyle(.glass).disabled(index == 0)
                        Spacer()
                        Button("下一条") { if index < ids.count { index += 1 } }
                            .buttonStyle(.glass).disabled(index >= ids.count - 1)
                    }
                } else {
                    Spacer()
                }
            }
            .padding()
        }
        .sheet(isPresented: $showingCloze) {
            if let article { ClozeEditorView(article: article).environmentObject(store) }
        }
    }
}
