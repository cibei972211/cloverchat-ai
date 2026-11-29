import Foundation

struct ChatTurn {
    let role: String
    let content: String
    /// 只有「这一批里最后一条用户消息」才挂图。
    /// 更早的图片一律降级成文字描述，否则一次请求的 body 会随对话长度线性膨胀。
    var imageData: Data? = nil
}

/// 一次完整回复的结果：正文 + 思考过程 + 花了几秒
struct ChatReply {
    var text: String
    /// 模型的 reasoning_content（DeepSeek / o 系列 / 中转常给）。空表示这家接口没给。
    var reasoning: String = ""
    /// 从发请求到收完的秒数
    var seconds: Double = 0
}

final class APIClient {
    // MARK: - 主对话

    /// 一次性拿到完整回复（v26 去掉流式）。
    ///
    /// 请求仍然用 `stream: true` 发出 —— 这条链路在各类中转/代理上都验证过，
    /// 兼容性最好；只是我们不再把每个 delta 抛给 UI，而是在这里攒完再一次性返回。
    /// 这样界面上就不存在「逐字重排 → 玻璃重绘 → 整屏闪」这一整类问题。
    ///
    /// - systemPrompt: 用户自己写的提示词 + 记忆块。两者都空时**完全不发送 system 消息**。
    func complete(config: APIConfig,
                  systemPrompt: String,
                  history: [ChatTurn]) async throws -> ChatReply {
        let started = Date()
        let messages = Self.buildMessages(systemPrompt: systemPrompt, history: history)

        let body: [String: Any] = [
            "model": config.model,
            "stream": true,
            "temperature": 0.85,
            "messages": messages,
        ]

        let (bytes, response) = try await URLSession.shared.bytes(for: makeRequest(config: config, body: body))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        var full = ""
        var thinking = ""
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = object["choices"] as? [[String: Any]] else { continue }

            // 兼容流式 delta
            if let delta = choices.first?["delta"] as? [String: Any] {
                // 思考过程：DeepSeek 系列叫 reasoning_content，部分中转叫 reasoning
                let piece = Self.text(of: delta, keys: ["reasoning_content", "reasoning"])
                if !piece.isEmpty {
                    thinking += piece
                    continue
                }
                if let body = delta["content"] as? String, !body.isEmpty {
                    full += body
                    continue
                }
            }
            // 兼容某些中转在 stream 模式下直接吐整段 message
            if let message = choices.first?["message"] as? [String: Any] {
                if thinking.isEmpty {
                    thinking = Self.text(of: message, keys: ["reasoning_content", "reasoning"])
                }
                if let body = message["content"] as? String, !body.isEmpty {
                    full = body
                }
            }
        }

        let trimmed = full.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw URLError(.cannotParseResponse)
        }
        return ChatReply(text: trimmed,
                         reasoning: thinking.trimmingCharacters(in: .whitespacesAndNewlines),
                         seconds: Date().timeIntervalSince(started))
    }

    /// 从字典里按多个候选键取字符串（有的接口给 null，as? String 自然是 nil）
    private static func text(of dict: [String: Any], keys: [String]) -> String {
        for key in keys {
            if let value = dict[key] as? String, !value.isEmpty { return value }
        }
        return ""
    }

    // MARK: - 记忆抽取

    /// 让模型从最近这几轮里挑出值得长期记住的事实。
    /// 返回空数组表示"没什么新的"；抛错由调用方静默处理。
    func extractMemories(existing: [String],
                         history: [ChatTurn],
                         config: APIConfig) async throws -> [String] {
        let system = """
        你是一个记忆整理器。从对话里提取值得长期记住的、关于用户的稳定信息：称呼、偏好、习惯、\
        正在做的事、重要的人与物、明确说过的目标或计划。

        规则：
        1. 只输出 JSON 字符串数组，例如 ["用户叫小苏","在学 SwiftUI","喜欢短句"]。
        2. 每条不超过 40 个汉字，用第三人称陈述，不要写「用户说」「他提到」。
        3. 不收录寒暄、临时情绪、一次性的操作指令、以及对话里现编的设定。
        4. 下面「已记住」里的内容不要重复。
        5. 除了 JSON 数组，不要输出任何别的东西。没有新信息就输出 []。
        """

        var userBlock = ""
        if !existing.isEmpty {
            userBlock += "已记住：\n" + existing.map { "- " + $0 }.joined(separator: "\n") + "\n\n"
        }
        userBlock += "对话：\n" + history.map { "\($0.role): \($0.content)" }.joined(separator: "\n")

        let body: [String: Any] = [
            "model": config.model,
            "stream": false,
            "temperature": 0.2,
            "max_tokens": 400,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": userBlock],
            ],
        ]

        let (data, response) = try await URLSession.shared.data(for: makeRequest(config: config, body: body))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let choices = object?["choices"] as? [[String: Any]]
        let message = choices?.first?["message"] as? [String: Any]
        guard let raw = message?["content"] as? String else { return [] }
        return Self.parseMemoryJSON(raw)
    }

    // MARK: - 内部

    private func makeRequest(config: APIConfig, body: [String: Any]) throws -> URLRequest {
        var base = config.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/chat/completions") else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = config.apiKey.trimmingCharacters(in: .whitespaces)
        if !key.isEmpty {
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// 组装 OpenAI 兼容的 messages。有图的那条走多模态 parts，其余走纯字符串。
    private static func buildMessages(systemPrompt: String, history: [ChatTurn]) -> [[String: Any]] {
        var messages: [[String: Any]] = []

        let trimmedPrompt = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrompt.isEmpty {
            messages.append(["role": "system", "content": trimmedPrompt])
        }

        for turn in history {
            if let imageData = turn.imageData {
                let parts: [[String: Any]] = [
                    ["type": "text", "text": turn.content],
                    ["type": "image_url",
                     "image_url": ["url": "data:image/jpeg;base64," + imageData.base64EncodedString()]],
                ]
                messages.append(["role": turn.role, "content": parts])
            } else {
                messages.append(["role": turn.role, "content": turn.content])
            }
        }
        return messages
    }

    /// 模型偶尔会包 ```json 围栏，或前后带一句废话 —— 这里把第一个 [...] 掏出来。
    private static func parseMemoryJSON(_ raw: String) -> [String] {
        guard let start = raw.firstIndex(of: "["),
              let end = raw.lastIndex(of: "]"),
              start < end else { return [] }
        let slice = String(raw[start...end])
        guard let data = slice.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        return list.compactMap { item in
            guard let text = item as? String else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }
}
