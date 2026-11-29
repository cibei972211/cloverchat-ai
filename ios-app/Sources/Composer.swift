import SwiftUI

// MARK: - 底部输入区：加号（47×47 玻璃）+ 主题/信息面板 + 麦克风/发送

struct Composer: View {
    @EnvironmentObject private var profile: ProfileModel
    @EnvironmentObject private var chat: ChatModel
    @EnvironmentObject private var speech: SpeechRecognizer

    let onPlus: () -> Void
    @Binding var draft: String
    @Binding var subject: String
    /// 待发送的附件（在输入区上方预览，发出去或手动删掉前一直挂着）
    @Binding var pendingAttachment: Attachment?

    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(spacing: 7) {
            if let pendingAttachment {
                attachmentPreview(pendingAttachment)
                    .padding(.horizontal, 16)
            }

            HStack(alignment: .bottom, spacing: 10) {
                plusButton
                inputPanel
            }
            .padding(.horizontal, 16)

            // 输入区正下方那行小字（v27）。名字跟着「应用外观」里改的名称走，
            // 用户在设置里改名，这里立刻跟着变。
            Text("\(profile.appName) 是一款 AI，可能会犯错")
                .font(.system(size: 10.5))
                .foregroundColor(.white.opacity(0.5))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
        }
        .padding(.bottom, 6)
        // 雾面背板（v28）：
        // Composer 现在是底部安全区里的浮层，消息会从它后面滑过去。
        // 没有这层背板的话，文字会清晰地穿过输入区周围的空白，比原来的一刀切更难看；
        // 有了它，滚到底部的消息是被「糊掉」的 —— 隐约可见、不刺眼，也没有硬切线。
        // 顶边用 alpha 渐变淡入，避免材质出现一条明显的「开始模糊」的横线。
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                LinearGradient(
                    colors: [Color.black.opacity(0.02), Color.black.opacity(0.16)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0), location: 0),
                        .init(color: .black.opacity(0.80), location: 0.26),
                        .init(color: .black, location: 0.58),
                        .init(color: .black, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .ignoresSafeArea(edges: .bottom)
        }
        .onChange(of: speech.transcript) { text in
            if speech.isRecording { draft = text }
        }
    }

    private var plusButton: some View {
        Button {
            inputFocused = false
            onPlus()
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 19, weight: .medium))
                .foregroundColor(.white)
                .frame(width: 47, height: 47)
        }
        .glassButton(cornerRadius: 24)
    }

    private var inputPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("主题", text: $subject)
                .font(.system(size: 15))
                .foregroundColor(.white.opacity(0.92))
                .padding(.horizontal, 2)
                .frame(height: 24)
                .submitLabel(.next)
                .onSubmit { inputFocused = true }

            Rectangle()
                .fill(Color.white.opacity(0.18))
                .frame(height: 0.8)
                .padding(.horizontal, 2)

            HStack(alignment: .bottom, spacing: 6) {
                TextField("iMessage信息", text: $draft, axis: .vertical)
                    .font(.system(size: 17))
                    .lineLimit(1...5)
                    .focused($inputFocused)
                    .submitLabel(.send)
                    // 键盘上的"发送"也给一次触感，和点按钮一致
                    .onSubmit {
                        Haptics.fire(.soft)
                        sendMessage()
                    }
                    .padding(.vertical, 6)

                // 一个按钮，两种形态（v23）。
                // 原来是 mic 和 send 两个 Button 交替出现：每次发完消息 draft 变空，
                // 两层原生玻璃被拆掉重建，就是一整下闪。现在只有一颗玻璃，换图标和着色。
                actionButton
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .glassPanel(cornerRadius: 22)
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespaces).isEmpty || pendingAttachment != nil
    }

    /// 输入区上方的附件预览条
    private func attachmentPreview(_ attachment: Attachment) -> some View {
        HStack(spacing: 9) {
            if let image = attachment.image() {
                Image(uiImage: image)
                    .resizable().scaledToFill()
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Image(systemName: attachment.systemIcon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 44, height: 44)
                    .background(Color.white.opacity(0.14),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(attachment.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text("会和这条消息一起发出去")
                    .font(.system(size: 10.5))
                    .foregroundColor(.white.opacity(0.52))
            }

            Spacer(minLength: 6)

            Button {
                Haptics.fire(.pick)
                pendingAttachment = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white.opacity(0.85))
                    .frame(width: 30, height: 30)
            }
            .glassButton(cornerRadius: 15, haptic: .pick)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .glassPanel(cornerRadius: 17)
    }

    private var actionButton: some View {
        Button {
            if canSend {
                sendMessage()
            } else {
                speech.toggle()
            }
        } label: {
            Image(systemName: speech.isRecording
                  ? "waveform"
                  : (canSend ? "arrow.up" : "mic.fill"))
                .font(.system(size: canSend ? 15 : 16, weight: canSend ? .bold : .regular))
                .foregroundColor(.white)
                .frame(width: 32, height: 32)
        }
        // 录音中染红，有内容时是蓝色玻璃，空时为无色玻璃
        .glassButton(cornerRadius: 16,
                     tint: speech.isRecording ? Palette.hangup : (canSend ? Palette.sendMid : .clear),
                     tintStrength: speech.isRecording ? 0.55 : (canSend ? 0.78 : 0.0),
                     haptic: .soft)
        .opacity(speech.isRecording || canSend ? 1 : 0.92)
    }

    private func sendMessage() {
        chat.send(text: draft, subject: subject, attachment: pendingAttachment)
        draft = ""
        subject = ""
        pendingAttachment = nil
        speech.stop()
    }
}
