import SwiftUI
import UIKit

struct APIConfig: Codable, Equatable {
    var baseUrl: String = ""
    var apiKey: String = ""
    var model: String = ""

    var isConfigured: Bool {
        !baseUrl.trimmingCharacters(in: .whitespaces).isEmpty
            && !model.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

/// 主动发言的预设：标题 + 给模型的指令
struct ProactivePreset: Identifiable {
    var id: String { title }
    let title: String
    let text: String
}

@MainActor
final class ProfileModel: ObservableObject {
    /// 默认就用朋友闲聊这一条，开关一打开就有内容可用
    static let defaultProactivePrompt = "像很熟的朋友那样，随手发一条日常消息：说说你现在在想什么，或者问一句对方在干嘛。一两句话，别长，也别提这条指令。"

    static let proactivePresets: [ProactivePreset] = [
        ProactivePreset(title: "朋友闲聊",
                        text: "像很熟的朋友那样，随手发一条日常消息：说说你现在在想什么，或者问一句对方在干嘛。一两句话，别长，也别提这条指令。"),
        ProactivePreset(title: "关心一下",
                        text: "发一条轻轻的问候，问问对方吃饭了没、累不累、在忙什么。语气自然，别像客服，不要说「很高兴为你服务」这类话。"),
        ProactivePreset(title: "分享小事",
                        text: "分享一件你刚刚想到的小事，带一点自己的情绪或看法，像真的在过自己的日子。不用非得问问题，一句话也行。"),
        ProactivePreset(title: "接着上次",
                        text: "看一眼前面的对话，挑一件还没聊完的事接着往下说。别重复说过的内容，也别从头总结，就当是话题自然接上了。"),
    ]

    @Published var name: String {
        didSet { defaults.set(name, forKey: "profile.name") }
    }
    @Published var themeID: String {
        didSet { defaults.set(themeID, forKey: "profile.theme") }
    }
    /// AI 提示词（system prompt）。默认空白，完全由用户自己写。
    @Published var systemPrompt: String {
        didSet { defaults.set(systemPrompt, forKey: "profile.prompt") }
    }
    /// 发完消息后等多少秒才真的发给 AI（0 = 立刻）。给用户连发几条的余地。
    @Published var replyDelaySeconds: Double {
        didSet { defaults.set(replyDelaySeconds, forKey: "profile.replyDelay") }
    }
    /// 主动发消息（v31）：到点让 AI 自己开口
    @Published var proactiveEnabled: Bool {
        didSet {
            defaults.set(proactiveEnabled, forKey: "profile.proactiveOn")
            // 刚从关到开：把计时起点设成现在，免得一打开就立刻蹦一条
            if proactiveEnabled && !oldValue {
                proactiveLastAt = Date()
            }
        }
    }
    /// 每隔多少分钟发一次
    @Published var proactiveIntervalMinutes: Double {
        didSet { defaults.set(proactiveIntervalMinutes, forKey: "profile.proactiveEvery") }
    }
    /// 主动发言时给模型的额外指令
    @Published var proactivePrompt: String {
        didSet { defaults.set(proactivePrompt, forKey: "profile.proactivePrompt") }
    }
    /// 上一次主动发出的时间（用来算下次到点没有）
    @Published var proactiveLastAt: Date? {
        didSet { defaults.set(proactiveLastAt, forKey: "profile.proactiveLast") }
    }

    @Published var apiConfig: APIConfig {
        didSet {
            if let data = try? JSONEncoder().encode(apiConfig) {
                defaults.set(data, forKey: "profile.api")
            }
        }
    }

    @Published private(set) var avatar: UIImage?
    @Published private(set) var customBackground: UIImage?
    /// App 内的应用名称（桌面上的名字由安装包决定，运行时改不了）
    @Published var appName: String {
        didSet { defaults.set(appName, forKey: "profile.appName") }
    }
    /// 用户自己裁剪的应用图标（存在本机 Documents，可导出、可打进下一版安装包）
    @Published private(set) var customIcon: UIImage?

    private let defaults = UserDefaults.standard
    private var docs: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var avatarURL: URL { docs.appendingPathComponent("avatar.jpg") }
    private var backgroundURL: URL { docs.appendingPathComponent("background.jpg") }
    private var iconURL: URL { docs.appendingPathComponent("custom-icon.jpg") }

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let storedName = defaults.string(forKey: "profile.name") ?? ""
        name = storedName.isEmpty ? "小树" : String(storedName.prefix(12))
        themeID = defaults.string(forKey: "profile.theme") ?? "clover"
        // 没存过就是空字符串 —— 不给任何默认人格提示词
        systemPrompt = defaults.string(forKey: "profile.prompt") ?? ""
        replyDelaySeconds = defaults.object(forKey: "profile.replyDelay") as? Double ?? 0
        proactiveEnabled = defaults.bool(forKey: "profile.proactiveOn")
        proactiveIntervalMinutes = defaults.object(forKey: "profile.proactiveEvery") as? Double ?? 30
        let savedProactive = defaults.string(forKey: "profile.proactivePrompt") ?? ""
        proactivePrompt = savedProactive.isEmpty ? ProfileModel.defaultProactivePrompt : savedProactive
        proactiveLastAt = defaults.object(forKey: "profile.proactiveLast") as? Date
        appName = defaults.string(forKey: "profile.appName") ?? "小树"
        customIcon = UIImage(contentsOfFile: docs.appendingPathComponent("custom-icon.jpg").path)
        if let data = defaults.data(forKey: "profile.api"),
           let config = try? JSONDecoder().decode(APIConfig.self, from: data) {
            apiConfig = config
        } else {
            apiConfig = APIConfig()
        }
        avatar = UIImage(contentsOfFile: docs.appendingPathComponent("avatar.jpg").path) ?? UIImage(named: "Avatar")
        if themeID == "custom" {
            customBackground = UIImage(contentsOfFile: docs.appendingPathComponent("background.jpg").path)
        }
    }

    func saveAvatar(_ data: Data) {
        do {
            try data.write(to: avatarURL, options: .atomic)
            avatar = UIImage(data: data)
        } catch { /* keep old avatar */ }
    }

    func saveBackground(_ data: Data) {
        try? data.write(to: backgroundURL, options: .atomic)
        customBackground = UIImage(data: data)
        themeID = "custom"
    }

    /// 存图标：转成 JPEG 掉 alpha（App 图标不允许带透明通道）
    func saveIcon(_ image: UIImage) {
        guard let data = image.jpegData(compressionQuality: 0.94),
              (try? data.write(to: iconURL, options: .atomic)) != nil else { return }
        customIcon = UIImage(data: data)
    }

    func resetIcon() {
        try? FileManager.default.removeItem(at: iconURL)
        customIcon = nil
    }

    func resetProfile() {
        name = "小树"
        avatar = UIImage(named: "Avatar")
        try? FileManager.default.removeItem(at: avatarURL)
    }
}
