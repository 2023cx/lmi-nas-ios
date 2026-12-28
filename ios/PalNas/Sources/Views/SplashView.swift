import SwiftUI

/// 开屏页：品牌 Logo + 名称 + 柔光渐变，1.6 秒后自动进入主界面，点击可跳过。
struct SplashView: View {
    let onDone: () -> Void
    @State private var appeared = false
    @State private var progress: CGFloat = 0

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.910, green: 0.941, blue: 1.000),
                    Color(red: 0.965, green: 0.961, blue: 1.000),
                    Color(red: 0.902, green: 0.980, blue: 0.988)
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            // 柔光球，与安卓开屏保持同一视觉语言
            RadialGradient(
                colors: [Color(red: 0.486, green: 0.422, blue: 1.000).opacity(0.20), .clear],
                center: .init(x: 0.18, y: 0.22), startRadius: 10, endRadius: 280
            )
            .ignoresSafeArea()
            RadialGradient(
                colors: [Color(red: 0.545, green: 0.361, blue: 0.965).opacity(0.17), .clear],
                center: .init(x: 0.86, y: 0.76), startRadius: 10, endRadius: 300
            )
            .ignoresSafeArea()
            RadialGradient(
                colors: [Color(red: 0.133, green: 0.827, blue: 0.933).opacity(0.14), .clear],
                center: .init(x: 0.5, y: 0.5), startRadius: 8, endRadius: 165
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                Image("AppSplashLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 112, height: 112)
                    .scaleEffect(appeared ? 1 : 0.84)
                    .opacity(appeared ? 1 : 0)
                    .shadow(color: Color(red: 0.25, green: 0.35, blue: 0.85).opacity(0.24),
                            radius: 22, y: 10)

                Text("掌纳思")
                    .font(.system(size: 28, weight: .bold))
                    .tracking(1.6)
                    .foregroundColor(Color(red: 0.118, green: 0.161, blue: 0.231))
                    .padding(.top, 18)
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 8)

                Text("私有云 · 个人 AI 云")
                    .font(.system(size: 13, weight: .medium))
                    .tracking(0.6)
                    .foregroundColor(Color(red: 0.392, green: 0.455, blue: 0.545))
                    .padding(.top, 8)
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 8)

                Capsule()
                    .fill(Color(red: 0.310, green: 0.490, blue: 1.000).opacity(0.16))
                    .frame(width: 132, height: 3)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(Color(red: 0.310, green: 0.490, blue: 1.000))
                            .frame(width: 132, height: 3)
                            .scaleEffect(x: progress, y: 1, anchor: .leading)
                    }
                    .padding(.top, 30)

                Text("正在进入…")
                    .font(.system(size: 11))
                    .foregroundColor(Color(red: 0.580, green: 0.639, blue: 0.722))
                    .padding(.top, 10)
            }
            .contentShape(Rectangle())
            .onTapGesture { onDone() }
        }
        .task {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) { appeared = true }
            withAnimation(.easeOut(duration: 1.6)) { progress = 1 }
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            withAnimation(.easeOut(duration: 0.30)) { onDone() }
        }
    }
}
