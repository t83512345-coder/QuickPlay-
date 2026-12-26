import SwiftUI

struct ShareGuideView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            guideRow(number: "1", title: "用 Chrome 打開任意網頁", detail: "進入你想看的影片頁，點右上角或底部的分享按鈕。")
            guideRow(number: "2", title: "打開分享選單的 App 列", detail: "向左滑動圖示列，點「更多」或「編輯動作」。")
            guideRow(number: "3", title: "啟用並釘選 QuickPlay", detail: "打開 QuickPlay 開關，再把它拖到常用 / 最愛，之後就能一鍵開啟。")
            guideRow(number: "4", title: "選擇播放模式", detail: "預設是 Action Extension 直開，關閉後立刻回到 Chrome。若要子母畫面，可改成跳轉主 App，或在播放中點「完整模式」。")

            VStack(alignment: .leading, spacing: 8) {
                Text("分享選單示意")
                    .font(.subheadline.weight(.semibold))
                HStack(spacing: 12) {
                    shareChip("訊息", systemImage: "message.fill", highlighted: false)
                    shareChip("QuickPlay", systemImage: "play.fill", highlighted: true)
                    shareChip("更多", systemImage: "ellipsis", highlighted: false)
                }
                .padding(.vertical, 6)
            }
            .padding(.top, 4)
        }
        .padding(.vertical, 6)
    }

    private func guideRow(number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.headline)
                .foregroundColor(.white)
                .frame(width: 28, height: 28)
                .background(Color.accentColor, in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func shareChip(_ title: String, systemImage: String, highlighted: Bool) -> some View {
        VStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(highlighted ? .white : .primary)
                .frame(width: 48, height: 48)
                .background(highlighted ? Color.accentColor : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }
}
