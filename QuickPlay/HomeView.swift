import SwiftUI
import UIKit

struct HomeView: View {
    @EnvironmentObject private var history: PlaybackHistory
    var onPlay: (PlaybackRequest) -> Void

    @State private var pastedURL = ""
    @State private var pasteError: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                pasteBar
                if history.items.isEmpty {
                    emptyState
                } else {
                    recentList
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("QuickPlay")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !history.items.isEmpty {
                        Button("清除") {
                            history.clearAll()
                        }
                    }
                }
            }
            .onAppear {
                history.reload()
            }
        }
    }

    private var pasteBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("貼上網址立即播放")
                .font(.headline)
            HStack(spacing: 8) {
                TextField("https:// 或影片網址", text: $pastedURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                Button("貼上") {
                    if let text = UIPasteboard.general.string {
                        pastedURL = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                .buttonStyle(.bordered)
            }
            Button {
                playPasted()
            } label: {
                Text("播放")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .disabled(pastedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button {
                playPasted(interactive: true)
            } label: {
                Text("網頁手動抓片")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.bordered)
            .disabled(pastedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if let pasteError {
                Text(pasteError)
                    .font(.footnote)
                    .foregroundColor(.red)
            }
        }
        .padding(16)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "film.stack")
                .font(.system(size: 42))
                .foregroundColor(.secondary)
            Text("還沒有最近播放")
                .font(.headline)
            Text("在 Chrome 開啟分享選單，點選 QuickPlay，或在上方貼上網址。")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
        }
    }

    private var recentList: some View {
        List {
            Section("最近播放") {
                ForEach(history.items) { item in
                    Button {
                        guard let url = item.pageLink else { return }
                        onPlay(PlaybackRequest(pageURL: url, startAt: item.lastPosition, source: "history"))
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "play.circle.fill")
                                .font(.title2)
                                .foregroundColor(.accentColor)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title)
                                    .font(.body.weight(.medium))
                                    .foregroundColor(.primary)
                                    .lineLimit(2)
                                Text(item.pageURL)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                HStack {
                                    if item.lastPosition > 3 {
                                        Text("看到 \(TimeFormatting.clock(item.lastPosition))")
                                    }
                                    if item.duration > 0 {
                                        Text("/ \(TimeFormatting.clock(item.duration))")
                                    }
                                }
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .onDelete { offsets in
                    history.delete(at: offsets)
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func playPasted(interactive: Bool = false) {
        pasteError = nil
        let raw = pastedURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = normalizedURL(from: raw) else {
            pasteError = "請輸入有效的 http 或 https 網址。"
            return
        }
        onPlay(PlaybackRequest(pageURL: url, startAt: nil, source: "paste", preferInteractiveCapture: interactive))
    }

    private func normalizedURL(from raw: String) -> URL? {
        if let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return url
        }
        if let url = URL(string: "https://\(raw)"), url.host != nil {
            return url
        }
        return nil
    }
}
