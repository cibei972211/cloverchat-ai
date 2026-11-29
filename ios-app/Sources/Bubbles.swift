import SwiftUI

// MARK: - 消息气泡 / 时间分隔 / 正在输入

struct MessageBubble: View {
    var message: ChatMessage?
    var liveText: String?

    init(message: ChatMessage) {
        self.message = message
        self.liveText = nil
    }

    init(liveText: String) {
        self.message = nil
        self.liveText = liveText
    }

    /// 思考过程是否展开（每个气泡自己记，不串）
    @State private var thinkingExpanded = false

    private var outgoing: Bool {
        message?.role == .user
    }

    private var text: String {
        message?.text ?? liveText ?? ""
    }

    var body: some View {
        // 对侧 Spacer 保底 52pt：短消息就贴着自己那边窄窄一条，
        // 长消息最多占到 (可用宽 - 52)，自然换行，不会每条都被拉成同样长度。
        HStack(alignment: .bottom, spacing: 0) {
            if outgoing { Spacer(minLength: 52) }
            bubbleCore
            if !outgoing { Spacer(minLength: 52) }
        }
        .transition(.asymmetric(
            insertion: .move(edge: .bottom).combined(with: .opacity),
            removal: .opacity
        ))
    }

    @ViewBuilder
    private var bubbleCore: some View {
        // maxWidth 只封顶不撑开；Spacer(minLength: 0) 保证窄屏不溢出
        let content = VStack(alignment: .leading, spacing: 3) {
            if !outgoing, let reasoning = message?.reasoning, !reasoning.isEmpty {
                thinkingBlock(reasoning, message?.thinkingSeconds)
                    .padding(.bottom, 4)
            }
            if let subject = message?.subject, !subject.isEmpty {
                Text(subject)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(outgoing ? Color.white.opacity(0.9) : Color.white.opacity(0.72))
            }
            if let attachment = message?.attachment {
                attachmentView(attachment)
            }
            if !text.isEmpty {
                if outgoing {
                    // 用户自己打的字原样显示，不解析 Markdown（他写 "**" 就是两个星号）
                    Text(text)
                        .font(.system(size: 16.5))
                        .lineSpacing(3)
                        .foregroundColor(.white)
                } else {
                    // AI 回复走 Markdown：标题、列表、表格、代码块、引用都能正常显示
                    MarkdownView(text: text, size: 16.5)
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 10)
        // 只要高度自适应，不要固定/弹性宽度：
        // 之前 .frame(maxWidth: 300) 是弹性 frame，在 HStack 里会被撑满成 300，所有气泡就一样长了。
        .fixedSize(horizontal: false, vertical: true)

        if outgoing {
            content.background(sendBubbleShape)
        } else {
            content.glassPanel(cornerRadius: 21)
        }
    }

    /// 思考过程：一行"思考过程 · 用时 X 秒"的小胶囊，点一下展开原文
    private func thinkingBlock(_ reasoning: String, _ seconds: Double?) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Button {
                Haptics.fire(.soft)
                withAnimation(.easeInOut(duration: 0.2)) {
                    thinkingExpanded.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10, weight: .semibold))
                    Text(thinkingLabel(seconds))
                        .font(.system(size: 12, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(thinkingExpanded ? 180 : 0))
                }
                .foregroundColor(.white.opacity(thinkingExpanded ? 0.85 : 0.55))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.08), in: Capsule())
            }
            .buttonStyle(PressScaleButtonStyle())

            if thinkingExpanded {
                Text(reasoning)
                    .font(.system(size: 12.5))
                    .lineSpacing(3)
                    .foregroundColor(.white.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.055),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func thinkingLabel(_ seconds: Double?) -> String {
        guard let seconds, seconds > 0 else { return "思考过程" }
        if seconds < 60 {
            return String(format: "思考过程 · 用时 %.0f 秒", seconds)
        }
        return String(format: "思考过程 · 用时 %d 分 %d 秒", Int(seconds) / 60, Int(seconds) % 60)
    }

    /// 附件：图片直接铺成圆角缩略图；文件给一个小卡片（图标 + 名字 + MIME）
    @ViewBuilder
    private func attachmentView(_ attachment: Attachment) -> some View {
        if let image = attachment.image() {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 178, height: 178)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
                )
                .padding(.bottom, 4)
        } else {
            HStack(spacing: 9) {
                Image(systemName: attachment.systemIcon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white.opacity(0.94))
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.15),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(attachment.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(attachment.mime)
                        .font(.system(size: 10.5))
                        .foregroundColor(.white.opacity(0.5))
                        .lineLimit(1)
                }
            }
            .padding(.bottom, 4)
        }
    }

    /// 用户气泡：纯色玻璃（不要渐变），只在边缘留一道细高光和轻投影
    private var sendBubbleShape: some View {
        let shape = RoundedRectangle(cornerRadius: 21, style: .continuous)
        return shape
            .fill(Palette.sendMid)
            .overlay(shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
            .shadow(color: Color.black.opacity(0.22), radius: 11, x: 0, y: 6)
    }
}

// MARK: - 时间分隔玻璃胶囊

struct TimeDivider: View {
    let time: Date

    var body: some View {
        Text(label)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundColor(.white.opacity(0.92))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .glassPanel(cornerRadius: 13)
            .padding(.vertical, 4)
    }

    var label: String {
        let formatter = DateFormatter()
        let now = Calendar.current.startOfDay(for: Date())
        let day = Calendar.current.startOfDay(for: time)
        let base: String
        if day == now {
            base = "今天"
        } else if day == Calendar.current.date(byAdding: .day, value: -1, to: now) {
            base = "昨天"
        } else {
            formatter.dateFormat = "M月d日"
            base = formatter.string(from: time)
        }
        formatter.dateFormat = "HH:mm"
        return base + " " + formatter.string(from: time)
    }
}

// MARK: - 正在输入（三点跳动）

struct TypingBubble: View {
    @State private var animating = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .fill(Color.white.opacity(0.9))
                        .frame(width: 7, height: 7)
                        .offset(y: animating ? -4 : 0)
                        .opacity(animating ? 1 : 0.5)
                        .animation(
                            .easeInOut(duration: 0.5)
                                .repeatForever(autoreverses: true)
                                .delay(Double(index) * 0.16),
                            value: animating
                        )
                }
            }
            .padding(.horizontal, 17)
            .padding(.vertical, 15)
            .glassPanel(cornerRadius: 21)
            Spacer(minLength: 0)
        }
        .onAppear { animating = true }
    }
}
