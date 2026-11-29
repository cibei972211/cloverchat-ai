import SwiftUI

@main
struct CloverChatApp: App {
    @StateObject private var profile: ProfileModel
    @StateObject private var memory: MemoryModel
    @StateObject private var chat: ChatModel

    init() {
        let profile = ProfileModel()
        let memory = MemoryModel()
        _profile = StateObject(wrappedValue: profile)
        _memory = StateObject(wrappedValue: memory)
        _chat = StateObject(wrappedValue: ChatModel(profile: profile, memory: memory))
        // 预热触感引擎：第一次点按钮就不会有握手延迟
        Haptics.prepare()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(profile)
                .environmentObject(memory)
                .environmentObject(chat)
                .preferredColorScheme(.dark)
        }
    }
}
