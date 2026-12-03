// CodeExplain —— 监视剪贴板，复制到 Python 代码时在悬浮窗里逐部件讲解。
// 引擎：keys.txt 里的 API key（按前缀自动选 DeepSeek / Anthropic / 自定义 OpenAI 兼容地址）或 claude CLI。
import Cocoa
import WebKit
import CryptoKit

// MARK: - 密钥文件：keys.txt 里放 key，按 key 的样子自动选接口

let keysPath = NSHomeDirectory() + "/.claude/skills/code-explain/keys.txt"

enum ApiKind { case openai, anthropic }

/// 一次 API 调用需要的全部信息
struct ApiSetup { var kind: ApiKind; var url: String; var key: String; var model: String; var label: String }

/// 根据 key 的前缀判断是哪家：sk-ant- → Anthropic；其他 sk- → DeepSeek。
/// 文件里写了 base_url= 时，一律按 OpenAI 兼容接口发到那个地址（Kimi、通义、OpenAI 等都适用）。
func detectSetup(key: String, baseURL: String?, model: String?) -> ApiSetup {
    if let base = baseURL {
        let u = base.hasSuffix("/chat/completions") ? base : base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/chat/completions"
        let host = URL(string: u)?.host ?? "API"
        return ApiSetup(kind: .openai, url: u, key: key, model: model ?? "deepseek-flash", label: host)
    }
    if key.hasPrefix("sk-ant-") {
        return ApiSetup(kind: .anthropic, url: "https://api.anthropic.com/v1/messages", key: key,
                        model: model ?? "claude-sonnet-5-5", label: "Anthropic")
    }
    return ApiSetup(kind: .openai, url: "https://api.deepseek.com/chat/completions", key: key,
                    model: model ?? "deepseek-flash", label: "DeepSeek")
}

/// 每次讲解前重新读文件，改了 key 不用重启。
/// 格式：# 开头是注释；第一行像 key 的内容就是要用的 key；可选 model=… / base_url=…
func loadApiSetup() -> ApiSetup? {
    var key: String?, model: String?, base: String?
    if let txt = try? String(contentsOfFile: keysPath, encoding: .utf8) {
        for raw in txt.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let low = line.lowercased()
            if low.hasPrefix("model=") { model = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces); continue }
            if low.hasPrefix("base_url=") { base = String(line.dropFirst(9)).trimmingCharacters(in: .whitespaces); continue }
            if key == nil {
                // 允许写成 "DEEPSEEK_API_KEY=sk-…" 或 "key: sk-…"
                var k = line
                if let r = k.range(of: #"^[A-Za-z_ ]+[=:]\s*"#, options: .regularExpression) { k.removeSubrange(r) }
                k = k.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                if k.count >= 16 && !k.contains(" ") && !k.contains("你的") { key = k }
            }
        }
    }
    if let k = key { return detectSetup(key: k, baseURL: base, model: model) }
    // 文件里没有，再退回环境变量（进程环境 → launchctl）
    for name in ["DEEPSEEK_API_KEY", "ANTHROPIC_API_KEY"] {
        var v = ProcessInfo.processInfo.environment[name] ?? ""
        if v.isEmpty {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            p.arguments = ["getenv", name]
            let o = Pipe(); p.standardOutput = o; p.standardError = Pipe()
            if (try? p.run()) != nil {
                p.waitUntilExit()
                v = String(data: o.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
        }
        if !v.isEmpty { return detectSetup(key: v, baseURL: nil, model: model) }
    }
    return nil
}

// MARK: - 配置

/// api：用 keys.txt 里的 key 调接口（哪家由 key 决定）；cli：用本机 claude 命令
enum Engine: String { case api, cli }

struct Config {
    var engine: Engine = loadApiSetup() != nil ? .api : .cli
    var claudeModel = "sonnet"
    var level = "detail"          // brief | detail
    var extraPrompt = ""
    var maxChars = 15000
}
var cfg = Config()

func parseArgs() {
    let d = UserDefaults.standard
    if let e = d.string(forKey: "engine2"), let v = Engine(rawValue: e) { cfg.engine = v }
    if let l = d.string(forKey: "level") { cfg.level = l }
    var it = CommandLine.arguments.dropFirst().makeIterator()
    while let a = it.next() {
        switch a {
        case "--engine": if let v = it.next(), let e = Engine(rawValue: v) { cfg.engine = e }
        case "--claude-model": if let v = it.next() { cfg.claudeModel = v }
        case "--level": if let v = it.next() { cfg.level = v }
        case "--prompt": if let v = it.next() { cfg.extraPrompt = v }
        case "--help", "-h":
            print("""
            code-explain [--engine api|cli] [--claude-model 名] [--level brief|detail] [--prompt "追加要求"]
            key 放在 \(keysPath)
            """); exit(0)
        default: break
        }
    }
}

// MARK: - 判断剪贴板里是不是 Python 代码

/// 返回一个分数，>= 3 视为 Python 代码。
/// 只用"Python 特有"的信号加分，用中文/大段散文减分——复制一段普通文字不该触发一次付费调用。
func pythonScore(_ s: String) -> Int {
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.count < 6 || t.count > cfg.maxChars { return 0 }
    let lines = t.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    var score = 0
    let strong: [String] = [
        #"^\s*def\s+\w+\s*\(.*\)\s*(->\s*[^:]+)?:\s*$"#, #"^\s*class\s+\w+.*:\s*$"#,
        #"^\s*(from\s+[\w.]+\s+)?import\s+[\w.*]+"#, #"^\s*(if|elif|while|for|with|try|except|else|finally)\b.*:\s*(#.*)?$"#,
        #"^\s*@\w+"#, #"if\s+__name__\s*==\s*['"]__main__['"]"#, #"^\s*return\b"#,
        #"\bprint\s*\("#, #"\bself\.\w+"#, #"^\s*>>>\s"#, #"\blambda\b.*:"#,
        #"[\[{(]\s*.+\s+for\s+\w+(\s*,\s*\w+)*\s+in\s+.+[\]})]"#,
    ]
    let weak: [String] = [
        #"^\s*\w+(\[[^\]]*\])?(\.\w+)*\s*[+\-*/]?=\s*\S"#, #"\bf["'][^"']*\{"#, #"\bNone\b|\bTrue\b|\bFalse\b"#,
        #"^\s*#"#, #"\w+\(.*\)\s*$"#,
    ]
    func hits(_ pats: [String]) -> Int {
        var n = 0
        for p in pats {
            guard let re = try? NSRegularExpression(pattern: p, options: [.anchorsMatchLines]) else { continue }
            if re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil { n += 1 }
        }
        return n
    }
    score += hits(strong) * 2 + hits(weak)
    // 缩进块是 Python 的强特征
    if lines.contains(where: { $0.hasPrefix("    ") || $0.hasPrefix("\t") }) && lines.contains(where: { $0.hasSuffix(":") }) { score += 2 }
    // 其他语言的强特征减分
    if t.contains("{") && t.contains("};") || t.range(of: #"\b(function|const|let|var|public|static|void|#include)\b"#, options: .regularExpression) != nil { score -= 3 }
    // 散文减分：中文占比高、行很长又没有符号
    let cjk = t.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
    let codeChars = t.filter { "()[]{}:=_.#'\"".contains($0) }.count
    if Double(cjk) > Double(t.count) * 0.3 && codeChars < 8 { score -= 4 }
    if lines.count == 1 && codeChars < 3 { score -= 2 }
    return score
}

// MARK: - 提示词

func buildPrompt(_ code: String) -> String {
    let depth = cfg.level == "brief"
        ? "简要模式：总览 + 按块讲解（每块 1–3 句），不必逐行。"
        : "详细模式：按块讲解，块内对新手不明显的写法逐个点到。"
    return """
    你是给零基础学生讲 Python 的老师。下面是学生从别处复制的一段 Python 代码，请用中文讲清楚它的各个部件分别起什么作用、背后的原理是什么。\(depth)

    输出格式（Markdown，窗口很窄：不要用表格，不要用一级标题）：
    ## 一句话总览
    这段代码整体在做什么，输入是什么、产出是什么。
    ## 逐块讲解
    按代码出现的顺序切成若干块。每块先用 ```python 代码块原样贴出这几行（较长时可只贴关键行），再用要点解释：
    - 每个部件（关键字、函数、参数、表达式）的作用；
    - 背后的原理（例如：为什么要缩进、这个函数返回什么类型、for 每轮拿到什么、这一行执行后变量变成什么）。
    ## 运行顺序
    用编号列表按实际执行顺序走一遍，必要时带一个具体的小例子说明数据怎么变化。
    ## 容易踩的坑
    2–4 条，只写和这段代码真正相关的。

    规则：不确定的地方（例如依赖外部库或未给出的函数）就明说"这里看不到定义，推测是…"，不要编造。代码有明显 bug 时在坑里指出。不要改写整段代码。\(cfg.extraPrompt.isEmpty ? "" : "\n补充要求：\(cfg.extraPrompt)")

    代码：
    ```python
    \(code)
    ```
    """
}

// MARK: - 调用模型（流式）

final class Explainer {
    var task: Task<Void, Never>?
    var proc: Process?

    func cancel() { task?.cancel(); task = nil; if let p = proc, p.isRunning { p.terminate() }; proc = nil }

    /// onDelta 在主线程累计调用；onDone(err) 结束
    func run(_ code: String, onDelta: @escaping (String) -> Void, onDone: @escaping (String?) -> Void) {
        runPrompt(buildPrompt(code), onDelta: onDelta, onDone: onDone)
    }

    func runPrompt(_ prompt: String, onDelta: @escaping (String) -> Void, onDone: @escaping (String?) -> Void) {
        cancel()
        switch cfg.engine {
        case .cli: runClaude(prompt, onDelta, onDone)
        case .api:
            guard let api = loadApiSetup() else {
                onDone("keys.txt 里没有找到 key：把 key 写进 \(keysPath) 后点 ↻，或切换到 Claude CLI。"); return
            }
            api.kind == .anthropic ? runAnthropic(api, prompt, onDelta, onDone) : runOpenAI(api, prompt, onDelta, onDone)
        }
    }

    /// Anthropic Messages API：x-api-key 头，SSE 里 content_block_delta 的 delta.text 是增量文字
    private func runAnthropic(_ api: ApiSetup, _ prompt: String, _ onDelta: @escaping (String) -> Void, _ onDone: @escaping (String?) -> Void) {
        var req = URLRequest(url: URL(string: api.url)!)
        req.httpMethod = "POST"; req.timeoutInterval = 120
        req.setValue(api.key, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["model": api.model, "max_tokens": 8000, "stream": true,
                                   "messages": [["role": "user", "content": prompt]]]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        stream(req, api.label, onDelta, onDone) { j in
            guard j["type"] as? String == "content_block_delta", let d = j["delta"] as? [String: Any] else { return nil }
            return d["text"] as? String
        }
    }

    /// OpenAI 兼容接口（DeepSeek 及其他 base_url）：Bearer 头，SSE 里 choices[0].delta.content 是增量文字
    private func runOpenAI(_ api: ApiSetup, _ prompt: String, _ onDelta: @escaping (String) -> Void, _ onDone: @escaping (String?) -> Void) {
        var req = URLRequest(url: URL(string: api.url)!)
        req.httpMethod = "POST"; req.timeoutInterval = 120
        req.setValue("Bearer \(api.key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["model": api.model, "stream": true,
                                   "messages": [["role": "user", "content": prompt]]]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        stream(req, api.label, onDelta, onDone) { j in
            guard let ch = (j["choices"] as? [[String: Any]])?.first, let d = ch["delta"] as? [String: Any] else { return nil }
            return d["content"] as? String
        }
    }

    /// 两家共用的 SSE 读取：逐行取 data: 后的 JSON，交给 pick 抽出增量文字
    private func stream(_ req: URLRequest, _ label: String, _ onDelta: @escaping (String) -> Void,
                        _ onDone: @escaping (String?) -> Void, pick: @escaping ([String: Any]) -> String?) {
        task = Task {
            do {
                let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
                    var msg = ""
                    for try await line in bytes.lines { msg += line; if msg.count > 300 { break } }
                    let m = msg
                    await MainActor.run { onDone("\(label) 返回 \(h.statusCode)：\(m.prefix(200))") }
                    return
                }
                for try await line in bytes.lines {
                    if Task.isCancelled { return }
                    guard line.hasPrefix("data:") else { continue }
                    let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    if payload == "[DONE]" { break }
                    guard let d = payload.data(using: .utf8),
                          let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
                    if let e = j["error"] as? [String: Any] {
                        let m = (e["message"] as? String) ?? "未知错误"
                        await MainActor.run { onDone("\(label) 报错：\(m)") }; return
                    }
                    // 推理模型先输出 reasoning_content，正文要等思考完才开始：这段时间提示"思考中"
                    if let ch = (j["choices"] as? [[String: Any]])?.first, let d = ch["delta"] as? [String: Any],
                       let r = d["reasoning_content"] as? String, !r.isEmpty {
                        await MainActor.run { onDelta("\u{0}THINK") }; continue
                    }
                    guard let txt = pick(j), !txt.isEmpty else { continue }
                    await MainActor.run { onDelta(txt) }
                }
                if !Task.isCancelled { await MainActor.run { onDone(nil) } }
            } catch {
                if !Task.isCancelled { await MainActor.run { onDone("网络错误：\(error.localizedDescription)") } }
            }
        }
    }

    private func findClaude() -> String? {
        let home = NSHomeDirectory()
        var dirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs += ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin"]
        return dirs.map { $0 + "/claude" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func runClaude(_ prompt: String, _ onDelta: @escaping (String) -> Void, _ onDone: @escaping (String?) -> Void) {
        guard let claude = findClaude() else { onDone("找不到 claude 命令"); return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: claude)
        // --setting-sources project：不加载用户级设置，避免全局输出风格/插件把"Insight"之类混进讲解
        p.arguments = ["-p", "--model", cfg.claudeModel, "--setting-sources", "project", "--output-format", "stream-json",
                       "--verbose", "--include-partial-messages", prompt]
        var env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        env["PATH"] = ((env["PATH"] ?? "").split(separator: ":").map(String.init)
            + ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]).joined(separator: ":")
        env["HOME"] = home
        p.environment = env
        p.currentDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        proc = p
        do { try p.run() } catch { onDone("启动 claude 失败：\(error.localizedDescription)"); return }
        DispatchQueue.global().async { [weak self] in
            var buf = Data(), gotAny = false, finalText = ""
            let h = out.fileHandleForReading
            while true {
                let chunk = h.availableData
                if chunk.isEmpty { break }
                buf.append(chunk)
                while let nl = buf.firstIndex(of: 0x0A) {
                    let lineData = buf[buf.startIndex..<nl]
                    buf.removeSubrange(buf.startIndex...nl)
                    guard let j = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else { continue }
                    if j["type"] as? String == "stream_event",
                       let ev = j["event"] as? [String: Any], ev["type"] as? String == "content_block_delta",
                       let d = ev["delta"] as? [String: Any], let txt = d["text"] as? String {
                        gotAny = true
                        DispatchQueue.main.async { onDelta(txt) }
                    } else if j["type"] as? String == "result", let r = j["result"] as? String {
                        finalText = r
                    }
                }
            }
            p.waitUntilExit()
            let stillMine = self?.proc === p
            if !stillMine { return }
            let errText = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            DispatchQueue.main.async {
                if !gotAny && !finalText.isEmpty { onDelta(finalText) }
                if !gotAny && finalText.isEmpty {
                    onDone(errText.isEmpty ? "claude 没有返回内容（退出码 \(p.terminationStatus)）" : String(errText.prefix(200)))
                } else { onDone(nil) }
            }
        }
    }
}

// MARK: - 术语知识库（glossary/base.json 基础库 + glossary/user.json AI 收录）

let glossDir = NSHomeDirectory() + "/.claude/skills/code-explain/glossary"

func loadJSONDict(_ path: String) -> [String: Any] {
    guard let d = FileManager.default.contents(atPath: path),
          let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
    return j
}

/// 合并两个库，user.json 里的同名条目覆盖基础库
func loadGlossary() -> [String: Any] {
    var g = loadJSONDict(glossDir + "/base.json")
    for (k, v) in loadJSONDict(glossDir + "/user.json") { g[k] = v }
    return g
}

func saveUserTerm(_ k: String, _ e: [String: Any]) {
    var u = loadJSONDict(glossDir + "/user.json")
    u[k] = e
    if let d = try? JSONSerialization.data(withJSONObject: u, options: [.prettyPrinted, .sortedKeys]) {
        try? d.write(to: URL(fileURLWithPath: glossDir + "/user.json"))
    }
}

/// 让当前引擎给一个术语写词条。非流式，返回 (词条, 错误)
func defineTerm(_ term: String, context: String, done: @escaping ([String: Any]?, String?) -> Void) {
    let prompt = """
    你在给零基础学 Python 的学生编一本术语表。请为术语「\(term)」写一条词条。
    下面是它出现的代码，仅用于判断这个术语在这里指什么（例如是哪个库的哪个函数）；词条本身要写成通用解释：
    ```python
    \(context)
    ```
    只输出一个 JSON 对象，不要任何其他文字，不要代码围栏。字段：
    {"zh": "中文名（4–8 字）", "cat": "类别，如 关键字/内置函数/字符串方法/标准库/第三方库/概念", "d": "定义：先说是什么，再说什么时候用，2–3 句中文，可用 `反引号` 标代码", "ex": "一个不超过 3 行的最小例子，可带 # 注释说明结果", "see": ["1–3 个相关术语"]}
    如果它是这段代码自己定义的变量或函数名、不是通用术语，d 里就说明它在这段代码里的作用，并在 cat 写"本段代码自定义"。
    """
    func finish(_ text: String?, _ err: String?) {
        guard let text = text else { DispatchQueue.main.async { done(nil, err ?? "没有返回内容") }; return }
        // 截出第一个 { 到最后一个 }，容忍模型多说的话或代码围栏
        guard let a = text.firstIndex(of: "{"), let b = text.lastIndex(of: "}"),
              let d = String(text[a...b]).data(using: .utf8),
              var e = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
            DispatchQueue.main.async { done(nil, "返回的不是 JSON：\(text.prefix(80))") }; return
        }
        e["k"] = term; e["src"] = "ai"; e["aka"] = e["aka"] ?? []
        if e["see"] == nil { e["see"] = [] }
        DispatchQueue.main.async { done(e, nil) }
    }
    if cfg.engine == .api, let api = loadApiSetup() {
        var req = URLRequest(url: URL(string: api.url)!)
        req.httpMethod = "POST"; req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["model": api.model, "messages": [["role": "user", "content": prompt]]]
        if api.kind == .anthropic {
            req.setValue(api.key, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body["max_tokens"] = 1500
        } else {
            req.setValue("Bearer \(api.key)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: req) { data, resp, error in
            if let error = error { finish(nil, "网络错误：\(error.localizedDescription)"); return }
            guard let data = data, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                finish(nil, "返回无法解析"); return }
            if let e = j["error"] as? [String: Any] { finish(nil, (e["message"] as? String) ?? "接口报错"); return }
            if api.kind == .anthropic {
                let t = (j["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined()
                finish(t, nil)
            } else {
                let t = ((j["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String
                finish(t, nil)
            }
        }.resume()
    } else {
        DispatchQueue.global().async {
            let home = NSHomeDirectory()
            let dirs = ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin"]
            guard let claude = dirs.map({ $0 + "/claude" }).first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
                finish(nil, "找不到 claude 命令"); return }
            let p = Process(); p.executableURL = URL(fileURLWithPath: claude)
            p.arguments = ["-p", "--model", "haiku", "--setting-sources", "project", prompt]
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = (dirs + ["/usr/bin", "/bin"]).joined(separator: ":"); env["HOME"] = home
            p.environment = env
            p.currentDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())
            let o = Pipe(); p.standardOutput = o; p.standardError = Pipe()
            do { try p.run() } catch { finish(nil, "启动 claude 失败"); return }
            let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            finish(String(data: d, encoding: .utf8), nil)
        }
    }
}

// MARK: - 记忆本（notebook/favorites.json 收藏 + notebook/summary.md 最近一次 AI 总结）

let bookDir = NSHomeDirectory() + "/.claude/skills/code-explain/notebook"

func loadFavs() -> [String: Any] { loadJSONDict(bookDir + "/favorites.json") }

func saveFav(_ k: String, _ meta: Any?) {
    var f = loadFavs()
    if let m = meta, !(m is NSNull) { f[k] = m } else { f.removeValue(forKey: k) }
    if let d = try? JSONSerialization.data(withJSONObject: f, options: [.prettyPrinted, .sortedKeys]) {
        try? d.write(to: URL(fileURLWithPath: bookDir + "/favorites.json"))
    }
}

func loadSummary() -> String { (try? String(contentsOfFile: bookDir + "/summary.md", encoding: .utf8)) ?? "" }

func summaryPrompt(_ favs: [String: Any], _ gloss: [String: Any]) -> String {
    var lines: [String] = []
    for k in favs.keys.sorted() {
        guard let e = gloss[k] as? [String: Any] else { continue }
        let ctx = ((favs[k] as? [String: Any])?["ctx"] as? String) ?? ""
        lines.append("- \(k)（\(e["zh"] ?? "")，\(e["cat"] ?? "")）：\(e["d"] ?? "")" + (ctx.isEmpty ? "" : "｜我在这行代码里遇到它：\(ctx)"))
    }
    return """
    我是零基础学 Python 的学生，下面是我在读代码时收藏的概念，请帮我做一份复习总结，用中文。
    输出 Markdown，窗口很窄：不要表格，不要一级标题。按这四节：
    ## 概念地图
    把这些概念按主题分成几组，每组说明它们之间是什么关系（谁是谁的一部分、谁配合谁使用），只写我收藏了的概念，可以顺带提一句它们依赖的基础概念。
    ## 易混对比
    挑出我收藏里最容易混淆的 2–4 对，每对用一两句话说清区别，最好带一个能一眼看出区别的小例子（```python 代码块）。没有易混的就跳过这一节。
    ## 一句话记忆
    每个概念一行：`术语`：一句最好记的话（可以用类比），不超过 25 字。
    ## 自测题
    出 5 道题，混合"这段代码输出什么""哪里会报错""用哪个概念"三种题型，题目里的代码要短。答案统一放到最后的「## 参考答案」一节，每题一两句解释，不要紧跟在题目后面——我要先自己做。

    我收藏的概念：
    \(lines.joined(separator: "\n"))
    """
}

// MARK: - 界面

let pageHTML = #"""
<!doctype html><html><head><meta charset="utf-8"><style>
:root{--popbg:#fbfbfd;--line:#d8d8de;--fg:#1d1d1f;--mute:#6e6e73;--bg:transparent;--code:#f2f2f5;--acc:#0a7cff;--kw:#a626a4;--str:#2e8b57;--com:#8a8a8e;--num:#c66a00;--fn:#2f6fdc}
@media (prefers-color-scheme:dark){:root{--popbg:#26262b;--line:#44444c;--fg:#ececf0;--mute:#9a9aa2;--code:#2a2a30;--acc:#5aa9ff;--kw:#d78ce8;--str:#8fd18f;--com:#8a8a92;--num:#f0a35e;--fn:#79b0ff}}
html,body{margin:0;background:var(--bg);color:var(--fg);font:14px/1.6 -apple-system,"PingFang SC",sans-serif}
#out{padding:4px 14px 40px}
h2{font-size:1.05em;margin:16px 0 6px;color:var(--acc)} h3{font-size:1em;margin:12px 0 4px}
p{margin:6px 0} ul,ol{margin:4px 0;padding-left:20px} li{margin:3px 0}
pre{background:var(--code);border-radius:8px;padding:8px 10px;overflow-x:auto;margin:8px 0;font-size:.92em;line-height:1.45}
code{font-family:"SF Mono",Menlo,monospace} :not(pre)>code{background:var(--code);padding:1px 4px;border-radius:4px;font-size:.9em}
.kw{color:var(--kw)}.str{color:var(--str)}.com{color:var(--com);font-style:italic}.num{color:var(--num)}.fn{color:var(--fn)}
.hint{color:var(--mute);padding:30px 16px;text-align:center;line-height:1.8}
.err{color:#d33;padding:12px 14px}
.term{border-bottom:1px dotted var(--acc);cursor:pointer}
pre .term{border-bottom:1px dotted currentColor}
:not(pre)>code.tq{cursor:pointer}
:not(pre)>code.tq:hover,.term:hover{background:color-mix(in srgb,var(--acc) 18%,transparent)}
#pop{position:fixed;display:none;z-index:9;width:340px;max-width:calc(100vw - 24px);max-height:62vh;overflow:auto;
 background:var(--popbg);color:var(--fg);border:1px solid var(--line);border-radius:10px;box-shadow:0 8px 28px rgba(0,0,0,.28);padding:10px 12px 12px;font-size:13.5px;line-height:1.55}
#pop .ph{display:flex;align-items:baseline;gap:6px;flex-wrap:wrap;padding-right:18px}
#pop .pk{font:600 15px "SF Mono",Menlo,monospace;color:var(--acc)} #pop .pz{font-weight:600}
.cat{font-size:11px;color:var(--mute);border:1px solid var(--line);border-radius:9px;padding:0 6px}
#pop .x{position:absolute;right:8px;top:6px;cursor:pointer;color:var(--mute);font-size:15px}
#pop pre{margin:8px 0 4px;font-size:12.5px}
#pop .see{margin-top:8px;display:flex;flex-wrap:wrap;gap:5px;align-items:center;font-size:12px;color:var(--mute)}
.chip{cursor:pointer;border:1px solid var(--line);border-radius:9px;padding:0 7px;color:var(--fg)}
.chip:hover{border-color:var(--acc);color:var(--acc)}
#pop .src{margin-top:8px;font-size:11px;color:var(--mute)}
#pop button{margin-top:8px;font:inherit;font-size:12.5px;padding:3px 10px;border-radius:6px;border:1px solid var(--acc);background:transparent;color:var(--acc);cursor:pointer}
.term.fav{border-bottom:2px solid #e8a300}
#pop .star,.card .star{cursor:pointer;color:#e8a300;font-size:16px;line-height:1}
#pop .star{position:absolute;right:30px;top:5px}
.bk-bar{display:flex;gap:6px;margin:4px 0 10px;flex-wrap:wrap}
.bk-bar button{font:inherit;font-size:12.5px;padding:3px 10px;border-radius:6px;border:1px solid var(--acc);background:transparent;color:var(--acc);cursor:pointer}
.bk-bar button:disabled{opacity:.5}
#bksum{border-left:3px solid #e8a300;padding:2px 0 2px 10px;margin:6px 0 14px}
.card{border:1px solid var(--line);border-radius:9px;padding:8px 10px;margin:8px 0;position:relative}
.card .ph{display:flex;align-items:baseline;gap:6px;flex-wrap:wrap;padding-right:22px}
.card .pk{font:600 14.5px "SF Mono",Menlo,monospace;color:var(--acc)} .card .pz{font-weight:600}
.card .star{position:absolute;right:9px;top:7px}
.card .meta{font-size:11.5px;color:var(--mute);margin-top:4px}
.card pre{font-size:12.5px;margin:6px 0 2px}
.cursor::after{content:"▍";color:var(--acc);animation:b 1s steps(1) infinite}@keyframes b{50%{opacity:0}}
</style></head><body><div id="pop"></div><div id="out"><div class="hint">复制一段 Python 代码（⌘C）<br>这里会逐块讲解它</div></div><script>
function esc(s){return s.replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;")}
const KW=/\b(def|class|return|if|elif|else|for|while|in|not|and|or|is|import|from|as|with|try|except|finally|raise|lambda|yield|pass|break|continue|global|nonlocal|assert|del|async|await|None|True|False|self)\b/g;
function hl(code){
  const out=[];let i=0;const re=/(#[^\n]*)|("""[\s\S]*?"""|'''[\s\S]*?'''|[rbfRBF]{0,2}"(?:\\.|[^"\\\n])*"|[rbfRBF]{0,2}'(?:\\.|[^'\\\n])*')/g;let m;
  while((m=re.exec(code))){out.push(plain(code.slice(i,m.index)));out.push(m[1]?`<span class="com">${esc(m[1])}</span>`:`<span class="str">${esc(m[2])}</span>`);i=re.lastIndex}
  out.push(plain(code.slice(i)));return out.join("");
  function plain(s){return esc(s).replace(KW,'<span class="kw">$1</span>').replace(/\b(\d+\.?\d*)\b/g,'<span class="num">$1</span>').replace(/\b([A-Za-z_]\w*)(?=\()/g,'<span class="fn">$1</span>')}
}
function inline(s){return esc(s).replace(/`([^`]+)`/g,"<code>$1</code>").replace(/\*\*([^*]+)\*\*/g,"<b>$1</b>")}
function md(src){
  const L=src.split("\n");let h="",inCode=false,buf=[],list=null;
  const close=()=>{if(list){h+=`</${list}>`;list=null}};
  for(const line of L){
    if(/^\s*```/.test(line)){if(inCode){h+=`<pre><code>${hl(buf.join("\n"))}</code></pre>`;buf=[];inCode=false}else{close();inCode=true}continue}
    if(inCode){buf.push(line);continue}
    let m;
    if((m=line.match(/^#{1,6}\s+(.*)/))){close();const lv=Math.min(3,Math.max(2,line.indexOf(" ")));h+=`<h${lv}>${inline(m[1])}</h${lv}>`}
    else if((m=line.match(/^\s*[-*]\s+(.*)/))){if(list!="ul"){close();h+="<ul>";list="ul"}h+=`<li>${inline(m[1])}</li>`}
    else if((m=line.match(/^\s*(\d+)[.)]\s+(.*)/))){if(list!="ol"){close();h+=`<ol start="${m[1]}">`;list="ol"}h+=`<li>${inline(m[2])}</li>`}
    else if(line.trim()===""){close()}
    else{close();h+=`<p>${inline(line)}</p>`}
  }
  if(inCode)h+=`<pre><code>${hl(buf.join("\n"))}</code></pre>`;close();return h;
}
let auto=true;
function setMd(s,streaming){inBook=false;lastMd=s;const o=document.getElementById("out");const atBottom=innerHeight+scrollY>=document.body.scrollHeight-40;
  o.innerHTML=md(s);annotate();if(streaming)o.lastElementChild&&o.lastElementChild.classList.add("cursor");if(streaming&&atBottom&&auto)scrollTo(0,document.body.scrollHeight)}
function setHint(s){inBook=false;document.getElementById("out").innerHTML=`<div class="hint">${s}</div>`;scrollTo(0,0)}
function setErr(s){document.getElementById("out").insertAdjacentHTML("beforeend",`<div class="err">⚠ ${esc(s)}</div>`)}
// ── 术语知识库 ──
let G={},IDX={},PROSE=null,curCode="";
function setGlossary(g){G=g;IDX={};
  for(const k in G){IDX[k]=k;IDX[k.toLowerCase()]=IDX[k.toLowerCase()]||k}
  for(const k in G)for(const a of (G[k].aka||[])){if(!IDX[a])IDX[a]=k;if(!IDX[a.toLowerCase()])IDX[a.toLowerCase()]=k}
  // 正文里自动识别的：含汉字、或带符号的术语名（纯英文单词太容易误伤，只在代码里识别）
  const names=Object.keys(IDX).filter(n=>n.length>=2&&(/[一-鿿]/.test(n)||/^(f-string|\*\*kwargs|\*args|__\w+__)$/.test(n)));
  names.sort((a,b)=>b.length-a.length);
  PROSE=names.length?new RegExp(names.map(n=>n.replace(/[.*+?^${}()|[\]\\]/g,"\\$&")).join("|"),"g"):null;
  annotate();
}
function setCode(c){curCode=c}
function look(t){
  if(!t)return null;t=t.trim();
  const tries=[t,t.replace(/\(.*\)$/,""),t.replace(/^\./,"").replace(/\(.*\)$/,"")];
  const last=t.replace(/\(.*\)$/,"").split(".").pop();tries.push(last);
  for(const x of tries){if(IDX[x])return IDX[x];if(IDX[x.toLowerCase()])return IDX[x.toLowerCase()]}
  return null;
}
function annotate(){
  const o=document.getElementById("out");if(!o)return;
  // 1) 行内代码：知识库里有的标 term，没有的也可点（tq），点了可让 AI 收录
  o.querySelectorAll(":not(pre)>code").forEach(c=>{const k=look(c.textContent);
    if(k){c.classList.add("term");c.dataset.k=k}else if(c.textContent.length<=40){c.classList.add("tq");c.dataset.t=c.textContent.trim()}});
  // 2) 代码块里的关键字和函数名
  o.querySelectorAll("pre .kw, pre .fn").forEach(sp=>{const k=look(sp.textContent);if(k){sp.classList.add("term");sp.dataset.k=k}});
  // 3) 正文里的中文术语：每个术语只标第一次出现
  markFav();
  if(!PROSE)return;const done=new Set();
  const w=document.createTreeWalker(o,NodeFilter.SHOW_TEXT,{acceptNode:n=>n.parentElement.closest("code,pre,.term,#pop")?NodeFilter.FILTER_REJECT:NodeFilter.FILTER_ACCEPT});
  const nodes=[];while(w.nextNode())nodes.push(w.currentNode);
  for(const n of nodes){const txt=n.nodeValue;PROSE.lastIndex=0;let m,last=0,frag=null;
    while((m=PROSE.exec(txt))){const k=IDX[m[0]];if(!k||done.has(k))continue;done.add(k);
      frag=frag||document.createDocumentFragment();frag.append(txt.slice(last,m.index));
      const sp=document.createElement("span");sp.className="term";sp.dataset.k=k;sp.textContent=m[0];frag.append(sp);last=m.index+m[0].length}
    if(frag){frag.append(txt.slice(last));n.replaceWith(frag)}}
  markFav();
}
const pop=()=>document.getElementById("pop");
let anchorRect=null;
function place(){const p=pop(),r=anchorRect;if(!r)return;
  const vw=document.documentElement.clientWidth,vh=document.documentElement.clientHeight;
  p.style.width=Math.min(340,vw-24)+"px";const w=p.offsetWidth,h=p.offsetHeight;
  let x=Math.min(Math.max(12,r.left),vw-w-12),y=r.bottom+6;if(y+h>vh-8)y=Math.max(8,r.top-h-6);
  p.style.left=x+"px";p.style.top=y+"px"}
function showTerm(k){const e=G[k];if(!e)return;const p=pop();
  const see=(e.see||[]).map(s=>IDX[s]||s).filter(s=>G[s]&&s!==k);
  p.innerHTML=`<span class="star" data-k="${esc(k)}" title="收藏到记忆本">${FAV[k]?"★":"☆"}</span><span class="x">✕</span><div class="ph"><span class="pk">${esc(e.k)}</span>${e.zh&&e.zh!==e.k?`<span class="pz">${esc(e.zh)}</span>`:""}<span class="cat">${esc(e.cat||"")}</span></div>
   <div>${inline(e.d||"")}</div>${e.ex?`<pre><code>${hl(e.ex)}</code></pre>`:""}
   ${see.length?`<div class="see">相关：${see.map(s=>`<span class="chip" data-k="${esc(s)}">${esc(s)}</span>`).join("")}</div>`:""}
   ${e.src==="ai"?`<div class="src">AI 收录 · 可在 glossary/user.json 里修改</div>`:""}`;
  p.style.display="block";place()}
function showUnknown(t){const p=pop();
  p.innerHTML=`<span class="x">✕</span><div class="ph"><span class="pk">${esc(t)}</span></div><div style="color:var(--mute);margin-top:4px">术语库里还没有这一条。</div><button data-ask="${esc(t)}">让 AI 解释并收录</button>`;
  p.style.display="block";place()}
function defining(t){const b=pop().querySelector("button");if(b){b.disabled=true;b.textContent="解释中…"}}
function defined(k,e){G[k]=e;IDX[k]=k;IDX[k.toLowerCase()]=IDX[k.toLowerCase()]||k;annotate();showTerm(k)}
function defineErr(t,msg){const b=pop().querySelector("button");if(b){b.disabled=false;b.textContent="重试"}
  pop().insertAdjacentHTML("beforeend",`<div class="err" style="padding:6px 0 0">⚠ ${esc(msg)}</div>`);place()}
function hidePop(){pop().style.display="none"}
document.addEventListener("click",ev=>{const el=ev.target;
  if(el.closest(".x")){hidePop();return}
  const st=el.closest(".star");if(st){toggleFav(st.dataset.k);return}
  const op=el.closest("button[data-op]");if(op){const o=op.dataset.op;
    if(o==="back"){inBook=false;lastMd?setMd(lastMd,false):setHint("复制一段 Python 代码（⌘C）<br>这里会逐块讲解它")}
    else if(o==="export")exportBook(); else post({op:o});return}
  const chip=el.closest(".chip");if(chip){if(!chip.closest("#pop"))anchorRect=chip.getBoundingClientRect();showTerm(chip.dataset.k);return}
  const ask=el.closest("button[data-ask]");if(ask){defining(ask.dataset.ask);post({op:"define",t:ask.dataset.ask,ctx:curCode.slice(0,1500)});return}
  if(el.closest("#pop"))return;
  const t=el.closest(".term,code.tq");
  if(t){anchorRect=t.getBoundingClientRect();t.dataset.k?showTerm(t.dataset.k):showUnknown(t.dataset.t);return}
  hidePop()});
document.addEventListener("keydown",e=>{if(e.key==="Escape")hidePop()});
addEventListener("wheel",e=>{if(!e.target.closest("#pop"))hidePop()},{passive:true});
// ── 收藏与记忆本 ──
let FAV={},inBook=false,lastMd="",bookSum="";
const post=m=>window.webkit.messageHandlers.ce.postMessage(m);
function setFavs(f){FAV=f||{};markFav()}
function markFav(){document.querySelectorAll("#out .term").forEach(t=>t.classList.toggle("fav",!!FAV[t.dataset.k]))}
function ctxLine(k){ // 收藏时记下这个术语出现在哪一行代码
  if(!curCode||/[\u4e00-\u9fff]/.test(k))return "";
  const line=curCode.split("\n").find(l=>l.includes(k));return line?line.trim().slice(0,120):""}
function toggleFav(k){const on=!FAV[k];
  if(on)FAV[k]={t:new Date().toISOString().slice(0,10),ctx:ctxLine(k)};else delete FAV[k];
  document.querySelectorAll(`.star[data-k="${CSS.escape(k)}"]`).forEach(s=>s.textContent=on?"★":"☆");
  markFav();post({op:"fav",k,on,meta:FAV[k]||null});
  if(inBook&&!on){const c=document.querySelector(`.card[data-k="${CSS.escape(k)}"]`);if(c)c.remove();bookCount()}}
function bookCount(){const h=document.getElementById("bkh");if(h)h.textContent=`★ 记忆本 · ${Object.keys(FAV).filter(k=>G[k]).length} 条`}
function bookCards(forExport){
  const ks=Object.keys(FAV).filter(k=>G[k]);const by={};
  for(const k of ks){const c=G[k].cat||"其他";(by[c]=by[c]||[]).push(k)}
  return Object.keys(by).sort().map(c=>`<h3>${esc(c)}</h3>`+by[c].sort((a,b)=>(FAV[a].t||"").localeCompare(FAV[b].t||"")).map(k=>{const e=G[k],f=FAV[k];
    const see=(e.see||[]).map(s=>IDX[s]||s).filter(s=>G[s]&&s!==k);
    return `<div class="card" data-k="${esc(k)}">${forExport?"":`<span class="star" data-k="${esc(k)}" title="取消收藏">★</span>`}
      <div class="ph"><span class="pk">${esc(e.k)}</span>${e.zh&&e.zh!==e.k?`<span class="pz">${esc(e.zh)}</span>`:""}<span class="cat">${esc(e.cat||"")}</span></div>
      <div>${inline(e.d||"")}</div>${e.ex?`<pre><code>${hl(e.ex)}</code></pre>`:""}
      ${f.ctx?`<div class="meta">见于：<code>${esc(f.ctx)}</code></div>`:""}
      ${see.length&&!forExport?`<div class="meta">相关：${see.map(s=>`<span class="chip" data-k="${esc(s)}">${esc(s)}</span>`).join(" ")}</div>`:""}
      <div class="meta">收藏于 ${esc(f.t||"")}</div></div>`}).join("")).join("");
}
function showBook(favs,summary){FAV=favs||FAV;bookSum=summary||"";inBook=true;hidePop();
  const n=Object.keys(FAV).filter(k=>G[k]).length;
  document.getElementById("out").innerHTML=`<h2 id="bkh">★ 记忆本 · ${n} 条</h2>
   <div class="bk-bar"><button data-op="summarize" ${n?"":"disabled"}>${bookSum?"重新总结":"AI 总结"}</button><button data-op="export" ${n?"":"disabled"}>导出</button><button data-op="back">返回讲解</button></div>
   <div id="bksum">${bookSum?md(bookSum):`<p style="color:var(--mute)">${n?"点「AI 总结」，把收藏的概念整理成概念地图、易混对比和自测题。":"还没有收藏。点讲解里带下划线的术语，在卡片右上角点 ☆ 收藏。"}</p>`}</div>
   <h2>收藏的概念</h2>${bookCards(false)}`;
  scrollTo(0,0)}
function bookSummary(s,streaming){if(!inBook)return;bookSum=s;const b=document.getElementById("bksum");if(!b)return;
  b.innerHTML=md(s);if(streaming&&b.lastElementChild)b.lastElementChild.classList.add("cursor");
  const btn=document.querySelector('[data-op="summarize"]');if(btn){btn.disabled=streaming;btn.textContent=streaming?"总结中…":"重新总结"}}
function bookErr(m){const b=document.getElementById("bksum");if(b)b.insertAdjacentHTML("beforeend",`<div class="err">⚠ ${esc(m)}</div>`);
  const btn=document.querySelector('[data-op="summarize"]');if(btn){btn.disabled=false;btn.textContent="重试"}}
function exportBook(){
  const css=document.querySelector("style").textContent;
  const html=`<!doctype html><html lang="zh"><head><meta charset="utf-8"><title>Python 记忆本</title><style>${css}
   html,body{background:#fff;color:#1d1d1f} body{max-width:760px;margin:0 auto;padding:24px 20px;font-size:15px}
   :root{--popbg:#fff;--line:#d8d8de;--fg:#1d1d1f;--mute:#6e6e73;--code:#f2f2f5;--acc:#0a7cff;--kw:#a626a4;--str:#2e8b57;--com:#8a8a8e;--num:#c66a00;--fn:#2f6fdc}
   .card{break-inside:avoid} h1{font-size:22px} @media print{body{padding:0}}</style></head><body>
   <h1>Python 记忆本</h1><p style="color:#6e6e73">${Object.keys(FAV).filter(k=>G[k]).length} 个收藏概念 · 导出于 ${new Date().toLocaleString("zh-CN")}</p>
   ${bookSum?`<h2>AI 总结</h2><div id="bksum">${md(bookSum)}</div>`:""}<h2>收藏的概念</h2>${bookCards(true)}</body></html>`;
  post({op:"export",html})}
function top0(){scrollTo(0,0)}
function zoom(d){const b=document.body;const cur=parseFloat(getComputedStyle(b).fontSize);b.style.fontSize=Math.max(11,Math.min(22,cur+d))+"px"}
</script></body></html>
"""#

final class Panel: NSPanel { override var canBecomeKey: Bool { true } }

final class DragBar: NSView { override var mouseDownCanMoveWindow: Bool { true } }

func jsString(_ s: String) -> String {
    let d = try! JSONSerialization.data(withJSONObject: [s])
    let a = String(data: d, encoding: .utf8)!
    return String(a.dropFirst().dropLast())
}

final class App: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    var win: Panel!
    var web: WKWebView!
    var status: NSTextField!
    var engineBtn: NSButton!
    var levelBtn: NSButton!
    var pauseBtn: NSButton!
    var paused = false
    var lastChange = NSPasteboard.general.changeCount
    var lastCode = ""
    var current = ""
    var acc = ""
    var cache: [String: String] = [:]   // 代码哈希+引擎+详细度 → 讲解，避免重复复制重复付费
    let explainer = Explainer()
    let bookExplainer = Explainer()
    var pageReady = false
    var timer: Timer?

    func applicationDidFinishLaunching(_ n: Notification) {
        let w: CGFloat = 460, h: CGFloat = 640
        let scr = NSScreen.main!.visibleFrame
        win = Panel(contentRect: NSRect(x: scr.maxX - w - 24, y: scr.maxY - h - 24, width: w, height: h),
                    styleMask: [.titled, .resizable, .closable, .fullSizeContentView, .nonactivatingPanel],
                    backing: .buffered, defer: false)
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.level = .floating
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.hidesOnDeactivate = false
        win.minSize = NSSize(width: 320, height: 260)
        win.setFrameAutosaveName("CodeExplainPanel")
        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].forEach { win.standardWindowButton($0)?.isHidden = true }

        let root = NSVisualEffectView()
        root.material = .popover; root.blendingMode = .behindWindow; root.state = .active
        win.contentView = root

        let bar = DragBar()
        bar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(bar)

        status = NSTextField(labelWithString: "监听剪贴板中")
        status.font = .systemFont(ofSize: 12); status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        func btn(_ t: String, _ sel: Selector, _ tip: String) -> NSButton {
            let b = NSButton(title: t, target: self, action: sel)
            b.bezelStyle = .inline; b.font = .systemFont(ofSize: 12); b.toolTip = tip
            return b
        }
        engineBtn = btn("", #selector(toggleEngine), "切换：keys.txt 里的 API / 本机 Claude CLI")
        levelBtn = btn("", #selector(toggleLevel), "切换讲解详细度")
        pauseBtn = btn("⏸", #selector(togglePause), "暂停/继续监听剪贴板")
        let stack = NSStackView(views: [status, engineBtn, levelBtn,
                                        btn("A−", #selector(zoomOut), "缩小字号"), btn("A+", #selector(zoomIn), "放大字号"),
                                        btn("↻", #selector(redo), "重新讲解当前剪贴板（忽略缓存，不判断是不是代码）"),
                                        btn("★本", #selector(openBook), "打开记忆本：收藏的概念与 AI 总结"),
                                        pauseBtn, btn("✕", #selector(quit), "退出")])
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(stack)

        let wc = WKWebViewConfiguration()
        wc.userContentController.add(self, name: "ce")
        web = WKWebView(frame: .zero, configuration: wc)
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        web.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(web)

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor), bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor), bar.heightAnchor.constraint(equalToConstant: 34),
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            web.topAnchor.constraint(equalTo: bar.bottomAnchor), web.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: root.trailingAnchor), web.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        refreshButtons()
        web.loadHTMLString(pageHTML, baseURL: nil)
        win.orderFrontRegardless()

        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.poll() }
    }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        pageReady = true; pushGlossary()
        if let d = try? JSONSerialization.data(withJSONObject: loadFavs()), let s = String(data: d, encoding: .utf8) { js("setFavs(\(s))") }
    }

    @objc func openBook() {
        guard let d = try? JSONSerialization.data(withJSONObject: loadFavs()), let f = String(data: d, encoding: .utf8) else { return }
        js("showBook(\(f),\(jsString(loadSummary())))")
        setStatus("记忆本 · \(loadFavs().count) 条收藏")
    }

    func summarize() {
        let favs = loadFavs()
        guard !favs.isEmpty else { return }
        var acc = ""
        setStatus("正在总结 \(favs.count) 个概念…")
        js("bookSummary('',true)")
        bookExplainer.runPrompt(summaryPrompt(favs, loadGlossary()), onDelta: { [weak self] t in
            guard let self = self else { return }
            if t == "\u{0}THINK" { self.setStatus("思考中…（总结）"); return }
            acc += t; self.js("bookSummary(\(jsString(acc)),true)")
        }, onDone: { [weak self] err in
            guard let self = self else { return }
            if let e = err { self.js("bookErr(\(jsString(e)))"); self.setStatus("总结失败"); return }
            try? acc.write(toFile: bookDir + "/summary.md", atomically: true, encoding: .utf8)
            self.js("bookSummary(\(jsString(acc)),false)"); self.setStatus("总结完成 · 已保存")
        })
    }

    func pushGlossary() {
        let g = loadGlossary()
        if let d = try? JSONSerialization.data(withJSONObject: g), let s = String(data: d, encoding: .utf8) {
            js("setGlossary(\(s))")
        }
    }

    /// 页面里点了「让 AI 解释并收录」
    func userContentController(_ uc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let b = message.body as? [String: Any] else { return }
        switch b["op"] as? String ?? "define" {
        case "fav":
            if let k = b["k"] as? String { saveFav(k, b["meta"]); setStatus((b["on"] as? Bool ?? false) ? "已收藏「\(k)」" : "已取消收藏「\(k)」") }
            return
        case "summarize": summarize(); return
        case "export":
            guard let html = b["html"] as? String else { return }
            let path = bookDir + "/记忆本.html"
            try? html.write(toFile: path, atomically: true, encoding: .utf8)
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
            setStatus("已导出并在浏览器打开（⌘P 可存 PDF）"); return
        default: break
        }
        guard let t = b["t"] as? String, !t.isEmpty else { return }
        let ctx = (b["ctx"] as? String) ?? ""
        setStatus("正在为「\(t)」写词条…")
        defineTerm(t, context: ctx) { [weak self] e, err in
            guard let self = self else { return }
            if let e = e, let d = try? JSONSerialization.data(withJSONObject: e), let s = String(data: d, encoding: .utf8) {
                saveUserTerm(t, e)
                self.js("defined(\(jsString(t)),\(s))"); self.setStatus("已收录「\(t)」到术语库")
            } else {
                self.js("defineErr(\(jsString(t)),\(jsString(err ?? "失败")))"); self.setStatus("收录失败")
            }
        }
    }

    func js(_ s: String) { if pageReady { web.evaluateJavaScript(s, completionHandler: nil) } }

    func refreshButtons() {
        engineBtn.title = cfg.engine == .api ? (loadApiSetup()?.label ?? "API(无key)") : "Claude CLI"
        levelBtn.title = cfg.level == "brief" ? "简" : "详"
    }

    func setStatus(_ s: String) { status.stringValue = s }

    func poll() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChange else { return }
        lastChange = pb.changeCount
        if paused { return }
        // 自己窗口里复制的讲解内容不再触发
        if NSApp.isActive && win.isKeyWindow { return }
        guard let s = pb.string(forType: .string) else { return }
        let code = s.trimmingCharacters(in: .newlines)
        if code == lastCode { return }
        let sc = pythonScore(code)
        if sc < 3 { setStatus("剪贴板不像 Python 代码 · 忽略（点 ↻ 可强制讲解）"); return }
        explain(code, force: false)
    }

    func key(_ code: String) -> String {
        let who = cfg.engine == .api ? (loadApiSetup().map { $0.url + $0.model } ?? "") : cfg.claudeModel
        let h = SHA256.hash(data: Data((code + cfg.engine.rawValue + who + cfg.level).utf8))
        return h.map { String(format: "%02x", $0) }.joined()
    }

    func explain(_ code: String, force: Bool) {
        lastCode = code; current = code
        js("setCode(\(jsString(code)))")
        let k = key(code)
        if !force, let hit = cache[k] {
            js("setMd(\(jsString(hit)),false);top0()")
            setStatus("已讲解（缓存）· \(code.split(separator: "\n").count) 行"); return
        }
        acc = ""
        refreshButtons()
        let name = cfg.engine == .api ? (loadApiSetup().map { "\($0.label) \($0.model)" } ?? "API") : "claude \(cfg.claudeModel)"
        setStatus("讲解中… \(name)")
        js("setHint('正在讲解 \(code.split(separator: "\n").count) 行代码…')")
        let started = Date()
        explainer.run(code, onDelta: { [weak self] t in
            guard let self = self, self.current == code else { return }
            if t == "\u{0}THINK" { if self.acc.isEmpty { self.setStatus("思考中… \(name)") }; return }
            if self.acc.isEmpty { self.setStatus("讲解中… \(name)") }
            self.acc += t
            self.js("setMd(\(jsString(self.acc)),true)")
        }, onDone: { [weak self] err in
            guard let self = self, self.current == code else { return }
            if let e = err {
                if self.acc.isEmpty { self.js("setHint('')") }
                self.js("setErr(\(jsString(e)))"); self.setStatus("出错 · 点 ↻ 重试"); self.lastCode = ""
            } else {
                self.js("setMd(\(jsString(self.acc)),false)")
                self.cache[k] = self.acc
                self.setStatus(String(format: "已讲解 · %@ · %.0f 秒", name, Date().timeIntervalSince(started)))
            }
        })
    }

    @objc func toggleEngine() {
        cfg.engine = cfg.engine == .api ? .cli : .api
        UserDefaults.standard.set(cfg.engine.rawValue, forKey: "engine2"); refreshButtons()
        if cfg.engine == .api && loadApiSetup() == nil { setStatus("keys.txt 里还没有 key"); return }
        setStatus("已切换到 \(engineBtn.title)，点 ↻ 用它重讲")
    }
    @objc func toggleLevel() {
        cfg.level = cfg.level == "brief" ? "detail" : "brief"
        UserDefaults.standard.set(cfg.level, forKey: "level"); refreshButtons()
        setStatus(cfg.level == "brief" ? "已切到简要模式" : "已切到详细模式")
    }
    @objc func togglePause() {
        paused.toggle(); pauseBtn.title = paused ? "▶" : "⏸"
        setStatus(paused ? "已暂停监听" : "监听剪贴板中")
        if paused { explainer.cancel() }
    }
    @objc func redo() {
        guard let s = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .newlines), !s.isEmpty else {
            setStatus("剪贴板里没有文字"); return }
        lastChange = NSPasteboard.general.changeCount
        explain(String(s.prefix(cfg.maxChars)), force: true)
    }
    @objc func zoomIn() { js("zoom(1)") }
    @objc func zoomOut() { js("zoom(-1)") }
    @objc func quit() { explainer.cancel(); NSApp.terminate(nil) }
}

// MARK: - 入口

parseArgs()
if let i = CommandLine.arguments.firstIndex(of: "--define"), i + 1 < CommandLine.arguments.count {
    // 调试：用当前引擎为一个术语写词条并打印（不写入 user.json）
    let term = CommandLine.arguments[i + 1]
    defineTerm(term, context: "") { e, err in
        if let e = e, let d = try? JSONSerialization.data(withJSONObject: e, options: [.prettyPrinted]) {
            print(String(data: d, encoding: .utf8)!)
        } else { print("失败：\(err ?? "")") }
        exit(0)
    }
    RunLoop.main.run()
}
if CommandLine.arguments.contains("--which-api") {
    // 调试：显示 keys.txt 会走哪个接口（key 只显示前 6 位）
    if let a = loadApiSetup() { print("\(a.label) · \(a.model) · \(a.url) · key \(a.key.prefix(6))…") } else { print("没有找到 key") }
    exit(0)
}
if CommandLine.arguments.contains("--test-detect") {
    // 调试：从 stdin 读文本，打印分数
    let s = String(data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8) ?? ""
    print(pythonScore(s)); exit(0)
}
let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
