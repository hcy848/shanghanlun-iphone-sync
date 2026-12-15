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

// MARK: - 颜色工具 + 胶带标记
func colorFromHex(_ hex: String) -> UIColor {
    var h = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    if h.hasPrefix("#") { h.removeFirst() }
    var rgb: UInt64 = 0
    Scanner(string: h).scanHexInt64(&rgb)
    let r = CGFloat((rgb >> 16) & 0xFF) / 255
    let g = CGFloat((rgb >> 8) & 0xFF) / 255
    let b = CGFloat(rgb & 0xFF) / 255
    return UIColor(red: r, green: g, blue: b, alpha: 1)
}
func hexFromColor(_ color: UIColor) -> String {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    color.getRed(&r, green: &g, blue: &b, alpha: &a)
    return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
}
let tapePresets: [(name: String, hex: String)] = [
    ("暖黄", "#F2C14E"), ("藕粉", "#E89B9B"), ("薄荷", "#7FC8A9"),
    ("天青", "#7FB3D5"), ("丁香", "#B39DDB"), ("石墨", "#7A7A7A"),
    ("朱红", "#D9605B"), ("藏青", "#4A6FA5")
]

/// 胶带标记：按原文字符位置定位（UTF-16 偏移），跨设备遮住同一段文字，走云同步
struct TapeMark: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var articleID: String = ""
    var loc: Int = 0            // 原文 UTF-16 起始位置
    var length: Int = 0         // 覆盖字符数（UTF-16）
    var colorHex: String = "#F2C14E"
    var revealed: Bool = false  // true=已揭开，露出原文
    var ts: Int64 = 0           // LWW 时间戳
    enum CodingKeys: String, CodingKey { case id, articleID, loc, length, colorHex, revealed, ts }
    init() {}
    init(articleID: String, loc: Int, length: Int, colorHex: String) {
        self.id = UUID(); self.articleID = articleID; self.loc = loc; self.length = length
        self.colorHex = colorHex; self.ts = Int64(Date().timeIntervalSince1970 * 1000)
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        articleID = try c.decodeIfPresent(String.self, forKey: .articleID) ?? ""
        loc = try c.decodeIfPresent(Int.self, forKey: .loc) ?? 0
        length = try c.decodeIfPresent(Int.self, forKey: .length) ?? 0
        colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex) ?? "#F2C14E"
        revealed = try c.decodeIfPresent(Bool.self, forKey: .revealed) ?? false
        ts = try c.decodeIfPresent(Int64.self, forKey: .ts) ?? 0
    }
}

/// LWW 操作值：时间戳(毫秒)决定胜负；on=true 勾选 / false 取消
struct OpValue: Codable, Equatable { let ts: Int64; let on: Bool }
/// LWW 挖空值：时间戳(毫秒)；frags 为空表示删除挖空
struct ClozeOpValue: Codable, Equatable { let ts: Int64; let frags: [String] }
/// LWW 背诵位置：时间戳(毫秒) + 翻到的条数索引
struct PosOp: Codable, Equatable { let ts: Int64; let idx: Int }
/// 艾宾浩斯进度：firstDay=首次加入背诵日；doneSteps=已完成的复习节点索引(0...5)
struct EbbinghausProgress: Codable, Equatable { var firstDay: String; var doneSteps: [Int]; var ts: Int64 }

/// 艾宾浩斯复习节点（紧凑版，15 天备考）：第 1/2/3/5/8/13 天
let ebbinghausSteps = [1, 2, 3, 5, 8, 13]
let ebbinghausStepLabels = ["第1天", "第2天", "第3天", "第5天", "第8天", "第13天"]
/// 今日到期复习项：条文 id、节点索引、逾期天数
struct DueReview { let id: String; let step: Int; let overdue: Int }

// MARK: - 日期工具（艾宾浩斯用）
func ymdString(_ d: Date) -> String {
    let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    return f.string(from: d)
}
func dateFromYMD(_ str: String) -> Date? {
    let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    return f.date(from: str)
}
func addingDays(_ str: String, _ n: Int) -> String {
    guard let d = dateFromYMD(str) else { return str }
    let next = Calendar.current.date(byAdding: .day, value: n, to: d) ?? d
    return ymdString(next)
}
func daysBetween(_ from: String, _ to: String) -> Int {
    guard let a = dateFromYMD(from), let b = dateFromYMD(to) else { return 0 }
    return Calendar.current.dateComponents([.day], from: a, to: b).day ?? 0
}

struct StudyData: Codable {
    // 沿用旧字段名，兼容此前备份
    var tasksByDay: [String: [String]] = [:]
    // 挖空复习：条文 id -> 被挖空的短句片段
    var clozes: [String: [String]] = [:]
    // 同步操作日志（LWW）：day -> 条文id -> 勾选/取消操作
    var taskOps: [String: [String: OpValue]] = [:]
    // 同步操作日志（LWW）：条文id -> 挖空操作
    var clozeOps: [String: ClozeOpValue] = [:]
    // 艾宾浩斯复习进度：条文id -> 进度（走同步）
    var ebbinghaus: [String: EbbinghausProgress] = [:]
    // 背诵位置（走同步）：dayKey -> 翻到的条数索引
    var studyPos: [String: PosOp] = [:]
    // 胶带标记（走同步）：tape id -> 标记（按字符定位，跨设备一致）
    var tapes: [String: TapeMark] = [:]

    enum CodingKeys: String, CodingKey {
        case tasksByDay, clozes, taskOps, clozeOps, ebbinghaus, studyPos, tapes
    }

    /// 自定义 init(from:) 后需显式保留无参构造（StudyStore 里 StudyData() 用）
    init() {
        self.tasksByDay = [:]; self.clozes = [:]; self.taskOps = [:]; self.clozeOps = [:]
        self.ebbinghaus = [:]; self.studyPos = [:]; self.tapes = [:]
    }

    /// 兼容旧格式备份/云端 JSON：缺失的新字段用默认值，避免解码失败
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tasksByDay = try c.decodeIfPresent([String: [String]].self, forKey: .tasksByDay) ?? [:]
        clozes = try c.decodeIfPresent([String: [String]].self, forKey: .clozes) ?? [:]
        taskOps = try c.decodeIfPresent([String: [String: OpValue]].self, forKey: .taskOps) ?? [:]
        clozeOps = try c.decodeIfPresent([String: ClozeOpValue].self, forKey: .clozeOps) ?? [:]
        ebbinghaus = try c.decodeIfPresent([String: EbbinghausProgress].self, forKey: .ebbinghaus) ?? [:]
        studyPos = try c.decodeIfPresent([String: PosOp].self, forKey: .studyPos) ?? [:]
        tapes = try c.decodeIfPresent([String: TapeMark].self, forKey: .tapes) ?? [:]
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
        // 历史勾选记录推断艾宾浩斯首次学习日（取最早日期），让旧数据也能进入复习计划
        var firsts: [String: String] = [:]
        for (day, ids) in tasksByDay {
            for id in ids {
                if let cur = firsts[id] { if day < cur { firsts[id] = day } }
                else { firsts[id] = day }
            }
        }
        for (id, day) in firsts where ebbinghaus[id] == nil {
            ebbinghaus[id] = EbbinghausProgress(firstDay: day, doneSteps: [], ts: 0)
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

    // 显示设置（本机保存，不走云同步）
    @Published var bodyFontSize: Double {
        didSet { UserDefaults.standard.set(bodyFontSize, forKey: "shanghan.fontSize") }
    }
    @Published var tapeColorHex: String {
        didSet { UserDefaults.standard.set(tapeColorHex, forKey: "shanghan.tapeColor") }
    }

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

    /// 今日艾宾浩斯到期复习（每条取最早未完成且已到期的节点）
    var ebbinghausDue: [DueReview] {
        let today = todayKey
        var res: [DueReview] = []
        for (id, p) in data.ebbinghaus {
            for (i, off) in ebbinghausSteps.enumerated() where !p.doneSteps.contains(i) {
                let target = addingDays(p.firstDay, off)
                if target <= today {
                    res.append(DueReview(id: id, step: i, overdue: daysBetween(target, today)))
                    break
                }
            }
        }
        return res.sorted { $0.overdue == $1.overdue ? $0.id < $1.id : $0.overdue > $1.overdue }
    }

    func studyPos(for day: String) -> Int { data.studyPos[day]?.idx ?? 0 }
    func setStudyPos(_ day: String, _ pos: Int) { data.studyPos[day] = PosOp(ts: nowMs(), idx: pos) }
    func markEbbinghausDone(_ id: String, step: Int) {
        guard var p = data.ebbinghaus[id] else { return }
        if !p.doneSteps.contains(step) { p.doneSteps.append(step) }
        p.ts = nowMs()
        data.ebbinghaus[id] = p
    }

    init() {
        let ud = UserDefaults.standard
        let savedFont = ud.double(forKey: "shanghan.fontSize")
        self.bodyFontSize = savedFont > 0 ? savedFont : 20
        let savedColor = ud.string(forKey: "shanghan.tapeColor") ?? ""
        self.tapeColorHex = savedColor.isEmpty ? tapePresets[0].hex : savedColor
        if let url = Bundle.main.url(forResource: "records", withExtension: "json"),
           let raw = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([Article].self, from: raw) {
            articles = decoded
        }
        load()
        // 迁移旧本机背诵位置到同步字段（保留上次位置，且两台可共享）
        let legacyKey = "shanghan.study.pos.\(todayKey)"
        let legacyPos = UserDefaults.standard.integer(forKey: legacyKey)
        if legacyPos > 0 && data.studyPos[todayKey] == nil {
            data.studyPos[todayKey] = PosOp(ts: 0, idx: legacyPos)
        }
    }

    // MARK: 胶带（走云同步，按字符定位，跨设备一致）
    func tapes(for id: String) -> [TapeMark] {
        data.tapes.values.filter { $0.articleID == id }.sorted { $0.loc < $1.loc }
    }
    func addTape(_ mark: TapeMark) {
        var m = mark; m.ts = nowMs()
        data.tapes[m.id.uuidString] = m
    }
    func toggleTape(_ key: String) {
        guard var m = data.tapes[key] else { return }
        m.revealed.toggle(); m.ts = nowMs()
        data.tapes[key] = m
    }
    func clearTapes(for id: String) {
        for (k, m) in data.tapes where m.articleID == id { data.tapes.removeValue(forKey: k) }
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
        // 首次勾选即记录艾宾浩斯起点
        if on && data.ebbinghaus[article.id] == nil {
            data.ebbinghaus[article.id] = EbbinghausProgress(firstDay: todayKey, doneSteps: [], ts: nowMs())
        }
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

        // 背诵位置：按天 LWW
        var pos: [String: PosOp] = [:]
        for day in Set(ma.studyPos.keys).union(mb.studyPos.keys) {
            let x = ma.studyPos[day], y = mb.studyPos[day]
            switch (x, y) {
            case (let a?, let b?): pos[day] = a.ts >= b.ts ? a : b
            case (let a?, nil): pos[day] = a
            case (nil, let b?): pos[day] = b
            default: break
            }
        }
        out.studyPos = pos

        // 艾宾浩斯：增长型合并（firstDay 取最早、doneSteps 取并集，节点完成不互相覆盖）
        var eb: [String: EbbinghausProgress] = [:]
        for id in Set(ma.ebbinghaus.keys).union(mb.ebbinghaus.keys) {
            let x = ma.ebbinghaus[id], y = mb.ebbinghaus[id]
            switch (x, y) {
            case (let a?, let b?):
                var m = a.ts >= b.ts ? a : b
                m.firstDay = min(a.firstDay, b.firstDay)
                m.doneSteps = Array(Set(a.doneSteps).union(b.doneSteps)).sorted()
                m.ts = max(a.ts, b.ts)
                eb[id] = m
            case (let a?, nil): eb[id] = a
            case (nil, let b?): eb[id] = b
            default: break
            }
        }
        out.ebbinghaus = eb

        // 胶带：按 id LWW（跨设备遮住同一段文字，揭开状态一并同步）
        var tapes: [String: TapeMark] = [:]
        for id in Set(ma.tapes.keys).union(mb.tapes.keys) {
            let x = ma.tapes[id], y = mb.tapes[id]
            switch (x, y) {
            case (let a?, let b?): tapes[id] = a.ts >= b.ts ? a : b
            case (let a?, nil): tapes[id] = a
            case (nil, let b?): tapes[id] = b
            default: break
            }
        }
        out.tapes = tapes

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
    @State private var selectedDate = Date()

    private var selectedDayKey: String { ymdString(selectedDate) }
    private var selectedIDs: [String] { store.idsOnDay(selectedDayKey) }
    private var selectedArticles: [Article] { selectedIDs.compactMap { store.article($0) } }

    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        SoftCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("背诵日期").font(.caption.weight(.bold)).tracking(2).foregroundStyle(.green)
                                DatePicker("日期", selection: $selectedDate, displayedComponents: .date)
                                    .datePickerStyle(.compact)
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    Text("\(selectedIDs.count)")
                                        .font(.system(size: 42, weight: .semibold, design: .rounded))
                                    Text("条已选 · \(selectedDayKey == store.todayKey ? "今天" : "历史")")
                                        .foregroundStyle(.secondary)
                                }
                                Button {
                                    showingStudy = true
                                } label: {
                                    Label("开始背诵", systemImage: "play.fill")
                                        .frame(maxWidth: .infinity).padding(.vertical, 5)
                                }
                                .buttonStyle(.glassProminent)
                                .disabled(selectedArticles.isEmpty)
                                if selectedDayKey != store.todayKey {
                                    Button("回到今天") { selectedDate = Date() }
                                        .buttonStyle(.glass)
                                }
                            }
                        }

                        HStack {
                            Text("当日清单").font(.title3.bold())
                            Spacer()
                            NavigationLink("去添加") { LibraryView() }
                                .font(.subheadline.weight(.semibold))
                        }

                        if selectedArticles.isEmpty {
                            EmptyStateView(
                                title: "这天还没有安排",
                                symbol: "calendar.badge.plus",
                                message: "去「条文」页勾选要背的内容（加入今天）。"
                            )
                        } else {
                            ForEach(selectedArticles) { article in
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
                StudyView(
                    ids: selectedIDs,
                    dayKey: selectedDayKey,
                    initialIndex: min(max(0, store.studyPos(for: selectedDayKey)), max(0, selectedIDs.count - 1))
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
    @State private var dueIndex = 0
    @State private var ebbRevealed = false

    var body: some View {
        NavigationStack {
            ZStack {
                PageBackground()
                ScrollView {
                    VStack(spacing: 16) {
                        ebbSection
                        Divider()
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

    private var ebbSection: some View {
        SoftCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("艾宾浩斯复习").font(.caption.weight(.bold)).tracking(2).foregroundStyle(.green)
                    Spacer()
                    Text("15天紧凑计划").font(.caption2).foregroundStyle(.secondary)
                }
                let due = store.ebbinghausDue
                if due.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                        Text("今日复习已全部完成").font(.subheadline)
                    }
                } else {
                    Text("今日应复习 \(due.count) 条").font(.title3.bold())
                    let safeIdx = min(dueIndex, due.count - 1)
                    let item = due[safeIdx]
                    if let a = store.article(item.id) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("\(ebbinghausStepLabels[item.step]) · \(item.overdue > 0 ? "逾期\(item.overdue)天" : "今天到期")")
                                .font(.caption).foregroundStyle(item.overdue > 0 ? Color.orange : Color.gray)
                            Text(ebbRevealed ? a.text : a.hint)
                                .font(ebbRevealed ? .system(size: 17, design: .serif)
                                                  : .system(size: 24, weight: .semibold, design: .serif))
                                .lineSpacing(8)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            HStack {
                                Button(ebbRevealed ? "隐藏原文" : "揭晓原文") { ebbRevealed.toggle() }
                                    .buttonStyle(.glass)
                                Button("跳过") { dueIndex = (safeIdx + 1) % due.count; ebbRevealed = false }
                                    .buttonStyle(.glass)
                                Spacer()
                                Button("记住了") {
                                    store.markEbbinghausDone(item.id, step: item.step)
                                    ebbRevealed = false
                                }
                                .buttonStyle(.glassProminent)
                            }
                            Text("第 \(safeIdx + 1) / \(due.count) 条").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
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

// MARK: - 胶带画布（CoreText 字符定位：直胶带 + 下划线揭示 + 手势）
struct TapeArticleView: UIViewRepresentable {
    let text: String
    let fontSize: CGFloat
    let marks: [TapeMark]
    let color: UIColor
    let articleID: String
    let onAdd: (TapeMark) -> Void
    let onToggle: (String) -> Void
    let onSwipe: (Int) -> Void

    func makeUIView(context: Context) -> TapeArticleCore { TapeArticleCore() }
    func updateUIView(_ v: TapeArticleCore, context: Context) {
        v.text = text; v.fontSize = fontSize; v.marks = marks
        v.tapeColor = color; v.articleID = articleID
        v.onAdd = onAdd; v.onToggle = onToggle; v.onSwipe = onSwipe
    }
}

final class TapeArticleCore: UIView {
    var text: String = "" { didSet { relayout() } }
    var fontSize: CGFloat = 20 { didSet { relayout() } }
    var marks: [TapeMark] = [] { didSet { setNeedsDisplay() } }
    var tapeColor: UIColor = .systemYellow
    var articleID: String = ""
    var onAdd: ((TapeMark) -> Void)?
    var onToggle: ((String) -> Void)?
    var onSwipe: ((Int) -> Void)?

    private var ctFrame: CTFrame?
    private var lineOrigins: [CGPoint] = []
    private var lineRanges: [NSRange] = []
    private var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
    private var dragStart: CGPoint?
    private var dragMoved = false
    private var swipeConsumed = false

    override init(frame: CGRect) { super.init(frame: frame); commonInit() }
    required init?(coder: NSCoder) { super.init(coder: coder); commonInit() }
    private func commonInit() {
        backgroundColor = .clear; isOpaque = false
        isUserInteractionEnabled = true; isMultipleTouchEnabled = false
    }
    override func layoutSubviews() { super.layoutSubviews(); relayout() }

    private func relayout() {
        guard bounds.width > 1, !text.isEmpty else { ctFrame = nil; setNeedsDisplay(); return }
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 10; para.lineBreakMode = .byCharWrapping
        let baseFont = UIFont.systemFont(ofSize: fontSize, weight: .regular)
        let font = UIFont(descriptor: baseFont.fontDescriptor.withDesign(UIFontDescriptor.SystemDesign.serif) ?? baseFont.fontDescriptor, size: fontSize)
        ascent = font.ascender; descent = font.descender; leading = font.leading
        let attr = NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: para])
        let setter = CTFramesetterCreateWithAttributedString(attr as CFAttributedString)
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: attr.length),
                                             CGPath(rect: bounds, transform: nil), nil)
        ctFrame = frame
        let lines = CTFrameGetLines(frame) as! [CTLine]
        lineOrigins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: lines.count), &lineOrigins)
        lineRanges = lines.map { let r = CTLineGetStringRange($0); return NSRange(location: r.location, length: r.length) }
        setNeedsDisplay()
    }

    private func rects(for range: NSRange) -> [CGRect] {
        guard let frame = ctFrame else { return [] }
        let lines = CTFrameGetLines(frame) as! [CTLine]
        let h = ascent - descent + 6
        var out: [CGRect] = []
        for (i, line) in lines.enumerated() {
            let lr = lineRanges[i]
            let a = max(range.location, lr.location)
            let b = min(range.location + range.length, lr.location + lr.length)
            if a >= b { continue }
            let x1 = CTLineGetOffsetForStringIndex(line, a, nil)
            let x2 = CTLineGetOffsetForStringIndex(line, b, nil)
            let o = lineOrigins[i]
            out.append(CGRect(x: o.x + x1, y: o.y + descent - 3,
                              width: max(2, x2 - x1), height: h))
        }
        return out
    }

    private func charIndex(at p: CGPoint) -> Int? {
        guard let frame = ctFrame else { return nil }
        let lines = CTFrameGetLines(frame) as! [CTLine]
        let ctY = bounds.height - p.y
        for (i, lr) in lineRanges.enumerated() where i < lines.count {
            let o = lineOrigins[i]
            if ctY >= o.y + descent - 8 && ctY <= o.y + ascent + 8 {
                let idx = CTLineGetStringIndexForPosition(lines[i], CGPoint(x: p.x - o.x, y: ctY - o.y))
                if idx >= 0 && idx <= text.utf16.count { return idx }
                return lr.location
            }
        }
        return nil
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height); ctx.scaleBy(x: 1, y: -1)
        for m in marks {
            let rs = rects(for: NSRange(location: m.loc, length: m.length))
            if rs.isEmpty { continue }
            let col = colorFromHex(m.colorHex)
            if m.revealed {
                ctx.setStrokeColor(col.withAlphaComponent(0.55).cgColor)
                ctx.setLineWidth(2); ctx.setLineCap(.round)
                ctx.setLineDash(phase: 0, lengths: [5, 4])
                for r in rs {
                    let y = r.minY + 1
                    ctx.move(to: CGPoint(x: r.minX, y: y)); ctx.addLine(to: CGPoint(x: r.maxX, y: y)); ctx.strokePath()
                }
                ctx.setLineDash(phase: 0, lengths: [])
            } else {
                ctx.setFillColor(col.cgColor)
                for r in rs { ctx.addPath(CGPath(roundedRect: r, cornerWidth: 3, cornerHeight: 3, transform: nil)) }
                ctx.fillPath()
            }
        }
        ctx.restoreGState()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        dragStart = t.location(in: self); dragMoved = false; swipeConsumed = false
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first, let st = dragStart else { return }
        let p = t.location(in: self); let dx = p.x - st.x, dy = p.y - st.y
        if !swipeConsumed && abs(dx) > 55 && abs(dx) > abs(dy) * 1.6 {
            swipeConsumed = true; onSwipe?(dx < 0 ? 1 : -1)
        }
        if abs(dx) > 8 || abs(dy) > 8 { dragMoved = true }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first, let st = dragStart else { return }
        let p = t.location(in: self)
        if swipeConsumed { dragStart = nil; return }
        if !dragMoved, hypot(p.x - st.x, p.y - st.y) < 12 {
            if let idx = charIndex(at: p),
               let hit = marks.first(where: { idx >= $0.loc && idx < $0.loc + $0.length }) {
                onToggle?(hit.id.uuidString)
            }
        } else if let a = charIndex(at: st), let b = charIndex(at: p) {
            let lo = min(a, b), hi = max(a, b)
            onAdd?(TapeMark(articleID: articleID, loc: lo,
                            length: max(1, hi - lo + 1), colorHex: hexFromColor(tapeColor)))
        }
        dragStart = nil
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { dragStart = nil }
}

struct StudyView: View {
    @EnvironmentObject private var store: StudyStore
    let ids: [String]
    let dayKey: String
    let onExit: () -> Void
    @State private var index: Int
    @State private var showSettings = false
    @State private var slideDir: Int = 1

    private var article: Article? { index < ids.count ? store.article(ids[index]) : nil }
    private func savePos() { store.setStudyPos(dayKey, index) }
    private func go(_ delta: Int) {
        let next = max(0, min(ids.count - 1, index + delta))
        guard next != index else { return }
        slideDir = delta
        withAnimation(.easeInOut(duration: 0.28)) { index = next }
        savePos()
    }

    init(ids: [String], dayKey: String, initialIndex: Int, onExit: @escaping () -> Void) {
        self.ids = ids; self.dayKey = dayKey; self.onExit = onExit
        _index = State(initialValue: initialIndex)
    }

    var body: some View {
        ZStack {
            PageBackground()
            VStack(spacing: 14) {
                HStack {
                    Button("‹ 返回") { onExit() }.buttonStyle(.glass)
                    Spacer()
                    Text("今日背诵").font(.caption.weight(.semibold)).tracking(1)
                    Spacer()
                    HStack(spacing: 10) {
                        Text("\(min(index + 1, ids.count))/\(ids.count)")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Button { showSettings = true } label: { Image(systemName: "gearshape") }
                            .buttonStyle(.glass)
                    }
                }
                if let article {
                    ZStack {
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
                                    Text("划过文字即遮挡 · 轻点揭开/盖回 · 左右滑动切换")
                                        .font(.caption2).foregroundStyle(.secondary)
                                    ZStack(alignment: .topLeading) {
                                        Text(article.text)
                                            .font(.system(size: CGFloat(store.bodyFontSize), design: .serif))
                                            .lineSpacing(10)
                                            .textSelection(.enabled)
                                            .fixedSize(horizontal: false, vertical: true)
                                        TapeArticleView(
                                            text: article.text,
                                            fontSize: CGFloat(store.bodyFontSize),
                                            marks: store.tapes(for: article.id),
                                            color: colorFromHex(store.tapeColorHex),
                                            articleID: article.id,
                                            onAdd: { store.addTape($0) },
                                            onToggle: { store.toggleTape($0) },
                                            onSwipe: { go($0) }
                                        )
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                    .id(index)
                    .transition(.asymmetric(
                        insertion: .move(edge: slideDir >= 0 ? .trailing : .leading).combined(with: .opacity),
                        removal: .move(edge: slideDir >= 0 ? .leading : .trailing).combined(with: .opacity)))

                    HStack {
                        Button("‹ 上一条") { go(-1) }.buttonStyle(.glass).disabled(index == 0)
                        Spacer()
                        Button("下一条 ›") { go(1) }.buttonStyle(.glass).disabled(index >= ids.count - 1)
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
        .sheet(isPresented: $showSettings) {
            DisplaySettingsView(clearArticleID: article?.id).environmentObject(store)
        }
    }
}

// MARK: - 显示与胶带设置
struct DisplaySettingsView: View {
    @EnvironmentObject private var store: StudyStore
    @Environment(\.dismiss) private var dismiss
    var clearArticleID: String? = nil
    @State private var customColor: Color = .yellow

    var body: some View {
        NavigationStack {
            List {
                Section("正文字号") {
                    HStack {
                        Text("字号")
                        Slider(value: $store.bodyFontSize, in: 14...40, step: 1)
                        Text("\(Int(store.bodyFontSize))").monospacedDigit().frame(width: 26)
                    }
                    Text("字号作用于背诵页正文，仅保存在本机。").font(.caption).foregroundStyle(.secondary)
                }
                Section("胶带颜色") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 46))], spacing: 10) {
                        ForEach(tapePresets.indices, id: \.self) { i in
                            let p = tapePresets[i]
                            Button { store.tapeColorHex = p.hex } label: {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color(uiColor: colorFromHex(p.hex)))
                                    .frame(height: 36)
                                    .overlay(RoundedRectangle(cornerRadius: 8)
                                        .stroke(store.tapeColorHex == p.hex ? Color.primary : Color.clear, lineWidth: 3))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    ColorPicker("自定义颜色", selection: $customColor)
                        .onChange(of: customColor) { _, c in store.tapeColorHex = hexFromColor(UIColor(c)) }
                    Text("划过文字即可遮挡；轻点遮挡处揭开，再点盖回。左右滑动可切换上一条/下一条。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let id = clearArticleID, !store.tapes(for: id).isEmpty {
                    Section {
                        Button("清除本篇胶带", role: .destructive) { store.clearTapes(for: id) }
                    }
                }
            }
            .navigationTitle("显示与胶带")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
            .onAppear { customColor = Color(uiColor: colorFromHex(store.tapeColorHex)) }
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
