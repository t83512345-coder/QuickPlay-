import SwiftUI

struct LoadingHUDView: View {
    var title: String
    var detail: String
    var foundCount: Int
    var onCancel: () -> Void
    var secondaryTitle: String? = nil
    var onSecondary: (() -> Void)? = nil

    var body: some View {
        ZStack {
            Color.black.opacity(0.92).ignoresSafeArea()
            VStack(spacing: 18) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .scaleEffect(1.25)
                Text(title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(.white)
                Text(detail)
                    .font(.system(size: 14))
                    .foregroundColor(.white.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                if foundCount > 0 {
                    Text("已找到 \(foundCount) 個來源")
                        .font(.footnote)
                        .foregroundColor(.white.opacity(0.7))
                }
                if let secondaryTitle, let onSecondary {
                    Button(action: onSecondary) {
                        Text(secondaryTitle)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 10)
                            .background(Color.accentColor.opacity(0.95), in: Capsule())
                    }
                }
                Button(action: onCancel) {
                    Text("取消")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(0.16), in: Capsule())
                }
                .padding(.top, 6)
            }
        }
    }
}

struct PlaybackErrorView: View {
    var message: String
    var onRetry: (() -> Void)?
    var onClose: () -> Void
    var secondaryTitle: String? = nil
    var onSecondary: (() -> Void)? = nil

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 34))
                    .foregroundColor(.yellow)
                Text("無法播放")
                    .font(.title3.weight(.semibold))
                    .foregroundColor(.white)
                Text(message)
                    .font(.body)
                    .foregroundColor(.white.opacity(0.86))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                VStack(spacing: 12) {
                    if let secondaryTitle, let onSecondary {
                        Button(secondaryTitle, action: onSecondary)
                            .buttonStyle(.borderedProminent)
                    }
                    HStack(spacing: 12) {
                        if let onRetry {
                            Button("重試", action: onRetry)
                                .buttonStyle(.borderedProminent)
                        }
                        Button("關閉", action: onClose)
                            .buttonStyle(.bordered)
                            .tint(.white)
                    }
                }
                .padding(.top, 6)
            }
        }
    }
}
