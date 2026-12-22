import SwiftUI
import UIKit

// MARK: - 极简 Markdown 解析
//
// 只处理 AI 回答里真正会出现的几种：段落、标题、无序列表、围栏代码块、工具请求。
// 行内用 AttributedString(markdown:) 解析（粗体、`行内代码`、链接）。
// 关键顺序：先把围栏块切出来，正文再交给行内解析——否则代码里的 * 和 ` 会被吃掉。

enum AIMDBlock {
    case text(String)
    case heading(String, Int)
    case bullets([String])
    case code(lang: String, code: String)
    case tool(AIToolSpec)
}

enum AIMarkdown {
    static func blocks(_ raw: String) -> [AIMDBlock] {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        if let only = wholeTool(text) { return [.tool(only)] }

        var out: [AIMDBlock] = []
        let lines = text.components(separatedBy: "\n")
        var i = 0
        var para: [String] = []

        func flushParagraph() {
            if para.isEmpty { return }
            let body = para.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            para.removeAll()
            if !body.isEmpty { out.append(.text(body)) }
        }

        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                flushParagraph()
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    body.append(lines[i])
                    i += 1
                }
                if i < lines.count { i += 1 }        // 跳过结束围栏
                let code = body.joined(separator: "\n")
                if let spec = toolSpec(lang: lang, code: code) {
                    out.append(.tool(spec))
                } else {
                    out.append(.code(lang: lang.isEmpty ? "text" : lang, code: code))
                }
                continue
            }

            if trimmed.hasPrefix("#") {
                flushParagraph()
                var level = 0
                for ch in trimmed {
                    if ch == "#" { level += 1 } else { break }
                }
                let title = String(trimmed.dropFirst(level)).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { out.append(.heading(title, min(level, 3))) }
                i += 1
                continue
            }

            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flushParagraph()
                var items: [String] = []
                while i < lines.count {
                    let s = lines[i].trimmingCharacters(in: .whitespaces)
                    if s.hasPrefix("- ") || s.hasPrefix("* ") {
                        items.append(String(s.dropFirst(2)))
                        i += 1
                    } else if s.isEmpty {
                        i += 1
                    } else {
                        break
                    }
                }
                if !items.isEmpty { out.append(.bullets(items)) }
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            para.append(trimmed)
            i += 1
        }
        flushParagraph()
        if out.isEmpty { out.append(.text(raw)) }
        return out
    }

    /// 4B 模型常把 {"action":"x","args":{}} 写成 {"action":"x","args:{}}（少个引号）。
    /// 只补这类明显笔误，不做模糊匹配，免得把普通代码块误判成动作。
    private static func parseDict(_ raw: String) -> [String: Any]? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let fixed = s
            .replacingOccurrences(of: "\"(\\w+)\\s*:", with: "\"$1\":", options: .regularExpression)
            .replacingOccurrences(of: ",\\s*([}\\]])", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "\u{201c}", with: "\"")
            .replacingOccurrences(of: "\u{201d}", with: "\"")
        for cand in [s, fixed] where !cand.isEmpty {
            if let d = cand.data(using: .utf8),
               let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                return o
            }
        }
        return nil
    }

    /// 整段就是一个动作 JSON（R1 蒸馏版经常这么输出，不带围栏）
    static func wholeTool(_ raw: String) -> AIToolSpec? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("{"), t.hasSuffix("}"),
              let dict = parseDict(t),
              let action = dict["action"] as? String,
              AIToolCatalog.isKnown(action) else { return nil }
        return spec(action: action, dict: dict)
    }

    private static func toolSpec(lang: String, code: String) -> AIToolSpec? {
        guard let dict = parseDict(code),
              let action = dict["action"] as? String, !action.isEmpty else { return nil }
        // 明确写了 tool 就照做（哪怕动作不存在，也让用户看到服务端的报错）；
        // json / 裸代码块则必须是已知动作，否则只是普通代码示例。
        if lang.lowercased() == "tool" { return spec(action: action, dict: dict) }
        guard AIToolCatalog.isKnown(action) else { return nil }
        return spec(action: action, dict: dict)
    }

    private static func spec(action: String, dict: [String: Any]) -> AIToolSpec {
        let args = dict["args"] as? [String: Any] ?? [:]
        var text = "{}"
        if !args.isEmpty,
           let d = try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys]),
           let s = String(data: d, encoding: .utf8) {
            text = s
        }
        return AIToolSpec(action: action, argsText: text)
    }

    static func inline(_ s: String) -> AttributedString {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let a = try? AttributedString(markdown: s, options: opts) { return a }
        return AttributedString(s)
    }
}

// MARK: - 工具执行状态（只在内存里，重开 App 就没了，和 Web 端一致）

struct AIToolRun: Equatable {
    var running = false
    var output: String?
    var error: String?

    static let idle = AIToolRun()
}

// MARK: - 工具卡片

struct AIToolCardView: View {
    let spec: AIToolSpec
    let run: AIToolRun?
    let onRun: () -> Void
    let onInterpret: () -> Void

    private var isWrite: Bool { AIToolCatalog.isWrite(spec.action) }
    private var isDanger: Bool { AIToolCatalog.isDanger(spec.action) }

    private var tint: Color {
        if isDanger { return .lmiBad }
        return isWrite ? .lmiWarn : .lmiBlue
    }

    private var tag: String {
        if isDanger { return "危险 · 需确认" }
        return isWrite ? "写操作 · 需确认" : "只读 · 自动执行"
    }

    /// 联网结果不在卡片里铺开：用户要的是答案，不是搜索结果原文。
    /// 全文仍然通过 interpret 回灌给模型。
    private var displayOutput: String? {
        guard let o = run?.output, !o.isEmpty else { return nil }
        switch spec.action {
        case "web_search": return "已联网搜索，结果已交给 AI 直接回答"
        case "web_fetch": return "已读取网页正文，已交给 AI 直接回答"
        default: return o
        }
    }

    private var isWebAction: Bool {
        spec.action == "web_search" || spec.action == "web_fetch"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(spec.action)
                    .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(.lmiText)
                Spacer(minLength: 4)
                Text(tag)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(tint)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(tint.opacity(0.12), in: Capsule())
            }

            Text(spec.argsText == "{}" ? "（无参数）" : spec.argsText)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(.lmiMuted)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let output = displayOutput {
                Divider()
                Text(output)
                    .font(.system(size: 12))
                    .foregroundColor(.lmiText)
                    .lineLimit(12)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let run, let err = run.error, !err.isEmpty {
                Divider()
                Text(err)
                    .font(.system(size: 12))
                    .foregroundColor(.lmiBad)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button(action: onRun) {
                    HStack(spacing: 5) {
                        if run?.running == true {
                            ProgressView().scaleEffect(0.6)
                        } else {
                            Image(systemName: "play.fill").font(.system(size: 10))
                        }
                        Text(run?.output != nil || run?.error != nil ? "重新执行" : (isWrite ? "确认执行" : "执行"))
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundColor(isWrite ? .white : tint)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(isWrite ? tint : tint.opacity(0.12), in: Capsule())
                }
                .buttonStyle(CardButtonStyle())
                .disabled(run?.running == true)

                if run?.output != nil && !isWebAction {
                    Button(action: onInterpret) {
                        Text("让 AI 解读")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(.lmiBlue)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Color.lmiBlue.opacity(0.1), in: Capsule())
                    }
                    .buttonStyle(CardButtonStyle())
                }
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .background(tint.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(tint.opacity(0.35), lineWidth: 0.9))
    }
}

// MARK: - 代码块

struct AICodeBlockView: View {
    let lang: String
    let code: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(lang)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.lmiMuted)
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                        .font(.system(size: 11))
                        .foregroundColor(.lmiBlue)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.lmiField)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.lmiText)
                    .textSelection(.enabled)
                    .padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(Color.lmiLine, lineWidth: 0.7))
    }
}

// MARK: - 一条 AI 回答的正文（Markdown + 工具卡片）

struct AIAnswerBody: View {
    let text: String
    @Binding var toolRuns: [String: AIToolRun]
    let onRun: (AIToolSpec) -> Void
    let onInterpret: (AIToolSpec) -> Void

    var body: some View {
        let blocks = AIMarkdown.blocks(text)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks.indices, id: \.self) { i in
                blockView(blocks[i])
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: AIMDBlock) -> some View {
        switch block {
        case .text(let s):
            Text(AIMarkdown.inline(s))
                .font(.system(size: 15))
                .foregroundColor(.lmiText)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .heading(let s, let level):
            Text(AIMarkdown.inline(s))
                .font(.system(size: level <= 1 ? 19 : (level == 2 ? 17 : 15.5), weight: .bold))
                .foregroundColor(.lmiText)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .bullets(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(items.indices, id: \.self) { j in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("·").foregroundColor(.lmiMuted)
                        Text(AIMarkdown.inline(items[j]))
                            .foregroundColor(.lmiText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 14.5))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

        case .code(let lang, let code):
            AICodeBlockView(lang: lang, code: code)

        case .tool(let spec):
            AIToolCardView(spec: spec,
                           run: toolRuns[key(spec)],
                           onRun: { onRun(spec) },
                           onInterpret: { onInterpret(spec) })
        }
    }

    private func key(_ spec: AIToolSpec) -> String { spec.action + "|" + spec.argsText }
}
