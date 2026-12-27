# QuickPlay

QuickPlay 是一款給自己用的 iPhone 影片播放器。你可以在 Chrome 打開影片頁，用分享選單把網址交給 QuickPlay，立刻用自訂手勢播放器觀看，看完再一秒回到 Chrome。

這個專案是原生 iOS SwiftUI App，不是網頁。因為你在 Windows 上開發，專案用 XcodeGen 描述，並附上 GitHub Actions，可在雲端 Mac 編出未簽名的 `QuickPlay-unsigned.ipa`，再於 Windows 用 Sideloadly 或 AltStore 側載到 iPhone。

> 僅供個人使用。請只播放你有權觀看的內容。使用 FairPlay 等 DRM 保護的影片無法在 QuickPlay 播放。

---

## 功能一覽

- **兩種開啟模式**（可在設定切換）
  - **Action Extension 直開**：Chrome 分享選單 → QuickPlay，播放器直接蓋在 Chrome 上。關閉或下滑後立刻回到 Chrome，沒有切 App 動畫。
  - **跳轉主 App 完整模式**：分享後打開 QuickPlay 主 App，支援子母畫面（PiP）與背景播放。左上角有「← Chrome」，可立刻回到 Chrome。
- **網頁影片解析**：可貼上或分享「直接影片網址」（`.mp4`、`.m3u8`、`.mov` 等），也可以分享一般網頁。App 會在背景載入頁面，找出可播放串流，並帶上 Referer、Cookie、User-Agent。
- **自訂手勢播放器**（不是系統內建播放器）
  - 左右雙擊：快退 / 快轉（預設 10 秒，可改 5 / 10 / 15 / 30 秒），連續點擊會累加。
  - 畫面左右滑動：精準拖曳時間軸。
  - 長按：暫時加速（預設 2.0x）。
  - 底部有大面積進度條、播放速度、鎖定、旋轉、來源選擇。
  - 自動記住每個網址的播放進度。
- **AI 字幕與翻譯**（V2 / V3）
  - 播放器底部可點 **AI字幕** 開關。V3 主 App 預設使用 **內建 Whisper（離線免下載）**，不必等待系統下載語音包。
  - 翻譯會先用 Apple 本機離線語言包；若尚未下載，會自動改用免 Key 即時備援，第一次啟動就能看到繁中字幕。
  - 也可改用 iOS 內建語音辨識，或 Groq / OpenAI / 自訂 OpenAI 相容 API 做高精度辨識與翻譯。
  - 支援雙語、僅繁中、僅原文；字幕會在控制列出現時自動上移，避免擋住進度條。
  - HLS 若無法即時擷取音訊，會自動改下載片段解碼。Action Extension 因記憶體限制，會改用 iOS 語音辨識，或請你改開完整模式。
- **萬用互動網頁抓片**（V3）
  - 背景解析仍會先快速嘗試。若遇到年齡確認、Cloudflare、登入或需要手動點播放，會自動改開可互動的網頁。
  - 首頁、載入畫面與播放器都有 **網頁手動抓片**。偵測到非廣告 `.m3u8` / `.mp4` 後，會帶上即時 Cookie、Referer、User-Agent，並顯示 **偵測到影片 · 接管播放**。
- **即時人臉濾鏡特效**（V3）
  - 播放器 HUD 有 **濾鏡**。關閉時走原本的 `AVPlayerLayer`；開啟後以 Metal 即時處理磨皮、瘦臉、大眼、嬰兒化、年輕化、老化，並保留手勢、字幕、PiP 與適應 / 填充。
- 介面為繁體中文。

---

## 你需要準備什麼

1. 一台 **Windows** 電腦（用來下載 IPA、側載）。
2. 一支 **iPhone**（iOS 16 或更新）。
3. 一個 **GitHub** 帳號。
4. iPhone 上已安裝 **Chrome**。
5. 側載工具擇一：
   - [Sideloadly](https://sideloadly.io/)（Windows 可用）
   - [AltStore](https://altstore.io/)（Windows 可用 AltServer）
6. 一組 **Apple ID**。免費 Apple ID 就能側載，但有限制，見下方說明。

你不需要 Mac，也不需要付費開發者帳號，就能走「GitHub 雲端編譯 + Windows 側載」這條路。

---

## 第一步：把專案放到 GitHub

1. 打開 [https://github.com/new](https://github.com/new) 建立一個新的空白儲存庫，例如名稱填 `QuickPlay`。
2. **不要**勾選自動產生 README（這個專案已經有 README）。
3. 在 Windows 安裝 [Git](https://git-scm.com/download/win)。
4. 打開「命令提示字元」或 PowerShell，進入這個專案資料夾，執行（請把網址換成你的儲存庫）：

```bat
git init
git add .
git commit -m "Add QuickPlay iOS app"
git branch -M main
git remote add origin https://github.com/你的帳號/QuickPlay.git
git push -u origin main
```

如果 GitHub 要求登入，依畫面指示完成即可。

---

## 第二步：用 GitHub Actions 編出 IPA

1. 打開你的 GitHub 儲存庫頁面。
2. 點上方 **Actions**。
3. 若第一次使用，點綠色按鈕允許執行 workflow。
4. 左側選 **Build unsigned IPA**。
5. 每次你 `git push`，或按 **Run workflow**，都會開始編譯。
6. 等工作變成綠色勾勾（通常數分鐘）。
7. 點進該次執行，在頁面下方 **Artifacts** 下載 **QuickPlay-unsigned**。
8. 解壓縮後會得到 `QuickPlay-unsigned.ipa`。

這個 IPA **沒有簽名**，不能直接裝到 iPhone，必須再用 Sideloadly 或 AltStore 用你的 Apple ID 簽名。

編譯流程會：

- 使用 `macos-14`，並選用已安裝的最新 Xcode 16.x
- 安裝 XcodeGen 與 CMake
- 下載內建 Whisper 模型 `ggml-base-q5_1.bin`（不放進 Git），並編譯 whisper.cpp 靜態庫
- 執行 `xcodegen generate`
- 以 Release、iphoneos、關閉簽名的方式建置
- 確認 `QuickPlay.app` 內含 `ggml-base-q5_1.bin`
- 把 `Payload/QuickPlay.app` 打成 `QuickPlay-unsigned.ipa`

---

## 第三步：在 Windows 側載到 iPhone

### 方法 A：Sideloadly（建議新手）

1. 安裝 [Sideloadly](https://sideloadly.io/) 與最新版 iTunes / Apple Devices（Sideloadly 需要 Apple 的 USB 驅動）。
2. 用傳輸線連接 iPhone，解鎖手機，若出現「信任這台電腦」請點信任。
3. 打開 Sideloadly。
4. 把 `QuickPlay-unsigned.ipa` 拖進 Sideloadly。
5. 輸入你的 Apple ID。
6. 按 **Start**，等待安裝完成。
7. 到 iPhone：**設定 → 一般 → VPN 與裝置管理**，點你的 Apple ID，選擇 **信任**。

### 方法 B：AltStore

1. 在 Windows 安裝 [AltServer](https://altstore.io/)。
2. 依 AltStore 說明，先把 AltStore 裝到 iPhone。
3. 用 AltStore 的 **My Apps → +** 選取 `QuickPlay-unsigned.ipa` 安裝。
4. 同樣到 **設定 → 一般 → VPN 與裝置管理** 信任開發者。

### 免費 Apple ID 的限制（很重要）

- 側載的 App 大約 **7 天**後會失效，需要重新安裝或重新整理。
- 同時側載的 App 數量有上限。
- 免費帳號常常 **無法啟用 App Group**。QuickPlay 已做好備援：若 App Group 被拿掉，會改用一般儲存空間。主 App 與分享擴充功能的設定、播放紀錄可能因此不同步，但各自仍可使用。
- 部分側載工具對 **Action Extension（分享選單擴充功能）** 支援不完整。若 Chrome 分享選單看不到 QuickPlay，請改開 QuickPlay 主 App，用首頁貼上網址播放；或改用對 Extension 支援較完整的側載方式後重裝。

---

## 第四步：把 QuickPlay 釘選到 Chrome 分享選單

1. 打開 iPhone 上的 **Chrome**，進入任意網頁。
2. 點分享按鈕（通常是方框加向上箭頭）。
3. 在下方 App 圖示列向左滑，點 **更多**。
4. 點右上角 **編輯**。
5. 找到 **QuickPlay**，打開開關。
6. 把 QuickPlay 拖到 **常用** 或列表最上方。
7. 之後在影片頁按分享，再點 **QuickPlay**，就能一鍵開啟。

主 App 的 **設定** 頁也有同樣的圖文說明。

---

## 怎麼用

### 從 Chrome 播放

1. 在 Chrome 打開影片頁或直接的影片連結。
2. 分享 → **QuickPlay**。
3. 若設定為「Action Extension 直開」，播放器會直接出現。
4. 看完後點 **關閉**，或從上往下滑，就會回到 Chrome。

### 改用完整模式（子母畫面 / 背景播放）

- 到 QuickPlay **設定**，把預設開啟模式改成 **跳轉主 App 完整模式**；或
- 在 Extension 播放器右上角點 **完整模式**，會帶著目前秒數打開主 App。

主 App 播放時：

- 左上角 **← Chrome** 會打開 `googlechrome://`，若失敗再試 `googlechromes://`。
- 底部也有 **← Chrome**。
- 可點子母畫面按鈕，然後回到主畫面或 Chrome，影片會以小窗繼續（系統允許時）。

### 在主 App 貼上網址

打開 QuickPlay → 首頁 → 貼上網址 → **播放**。最近播放會列出進度，可左滑刪除。

---

## 播放手勢

| 手勢 | 效果 |
| --- | --- |
| 點一下畫面 | 顯示 / 隱藏控制列 |
| 左半邊雙擊 | 快退（可在設定改秒數） |
| 右半邊雙擊 | 快轉，連續雙擊會累加秒數 |
| 左右滑動 | 拖曳時間軸，中央顯示目標時間與 `+00:15` / `-00:08` |
| 左半邊上下滑動 | 調整亮度 |
| 右半邊上下滑動 | 調整音量 |
| 長按 | 暫時加速，放開後恢復原本速度 |
| 底部進度條 | 至少 44pt 高度，方便手指拖曳 |
| 鎖定 | 避免誤觸快轉或滑動 |
| AI字幕 | 點一下開關 AI 字幕；長按或點旁邊選項可切換語言、引擎與顯示方式 |
| 濾鏡 | 開啟即時人臉濾鏡抽屜，可選原圖 / 磨皮 / 瘦臉 / 嬰兒化 / 年輕化 / 老化，並微調滑桿 |
| 抓片 | 打開互動網頁抓片，手動登入或點擊播放後再接管串流 |
| 左上角關閉 / ← Chrome | 離開播放器。請用這個按鈕，不要靠下滑關閉 |

---

## 設定項目

- 預設開啟模式：Action Extension 直開 / 跳轉主 App 完整模式
- 雙擊快轉秒數：5、10、15、30
- 長按加速倍率：1.5x、2.0x、3.0x
- 水平滑動靈敏度：低、中、高
- 是否顯示返回 Chrome 按鈕
- AI 字幕與翻譯：預設引擎（主 App 預設內建 Whisper）、來源語言（預設英文，日文緊接在旁）、顯示方式（預設雙語）、字幕大小、HLS 音訊備援
- 狀態列會顯示「內建 Whisper 多國語音模型：已內建」與「翻譯：自動（本機離線＋免 Key 即時備援）」
- 互動抓片自動接管
- 高精度 API：Groq / OpenAI / 自訂 Base URL、API Key、Whisper 與翻譯模型

---

## 哪些影片播得出來、哪些不行

**通常可以：**

- 直接的 `.mp4`、`.mov`、`.m3u8` 網址
- 頁面上有標準 `<video>` 播放器、且串流未加密的網站

**通常不行：**

- Netflix、Disney+、部分電視台等使用 **FairPlay DRM** 的影片  
  畫面會顯示：「此影片使用 FairPlay 等數位版權保護（DRM），QuickPlay 無法播放。請回到 Chrome 繼續觀看。」
- 必須登入、且登入狀態只存在 Chrome Cookie 裡的網站（QuickPlay 讀不到 Chrome 的 Cookie）
- 只用特殊加密或 blob / MSE、又沒有露出 m3u8 / mp4 網址的播放器

若頁面旁邊有小型、靜音循環或片長很短的廣告影片，QuickPlay 會先略過它們，並繼續尋找主影片（包含 iframe 裡的播放器與 HLS `.m3u8`）。若找到多個來源，播放前或播放中都可以改選；疑似廣告會標示出來，預設不會自動播放。

---

## 在 Mac 上本機開啟（選用）

如果你之後有 Mac：

```bash
brew install xcodegen cmake
bash scripts/prepare-whisper.sh
xcodegen generate
open QuickPlay.xcodeproj
```

用自己的開發團隊簽名後，即可從 Xcode 裝到實機。

---

## 專案結構

```
QuickPlay/                 主 App（首頁、設定、完整播放、PiP、返回 Chrome）
QuickPlayAction/           Chrome 分享選單用的 Action Extension
Shared/                    兩邊共用：設定儲存、影片解析、手勢播放器、AI 字幕
project.yml                XcodeGen 專案定義
.github/workflows/build-ipa.yml
```

重要設定：

- App Group：`group.com.quickplay.shared`（失敗時自動改用標準 UserDefaults）
- URL Scheme：`quickplay://play?url=<編碼後網址>&source=chrome`
- 主 App 可查詢 `googlechrome`、`googlechromes`
- 允許 HTTP 串流（`NSAllowsArbitraryLoads`）
- 語音辨識權限說明：`NSSpeechRecognitionUsageDescription`
- 版本：3.0.0（Bundle ID 維持不變，可覆蓋安裝）
- Extension 內不呼叫 `UIApplication.shared`，改走 responder chain 開啟網址

---

## 常見問題

**GitHub Actions 失敗**  
點進紅色的那次執行，查看 Build 步驟的錯誤。確認儲存庫裡有 `project.yml`、`QuickPlay/`、`QuickPlayAction/`、`Shared/`。

**下載的 IPA 無法直接安裝**  
這是正常的。未簽名 IPA 一定要經過 Sideloadly 或 AltStore。

**iPhone 顯示「不受信任的開發者」**  
到 **設定 → 一般 → VPN 與裝置管理** 信任你的 Apple ID。

**Chrome 分享選單沒有 QuickPlay**  
先確認 App 已安裝並信任；再到分享選單的「更多 / 編輯」打開 QuickPlay。若側載工具沒有裝上 Extension，分享選單就不會出現，請改用主 App 貼上網址。

**按了 QuickPlay 卻沒有播放器**  
等幾秒讓它解析頁面。若逾時，可重試，或把網址貼到主 App。DRM 或找不到影片時，畫面會用中文說明原因。

**7 天後 App 打不開**  
免費 Apple ID 的側載有效期限到了，用 Sideloadly / AltStore 再裝一次即可。播放紀錄若存在本機，重裝後可能會清空。

**想回到 Chrome，但沒反應**  
確認已安裝 Chrome。主 App 會先試 `googlechrome://`，再試 `googlechromes://`。

---

## 授權與用途

此專案以個人側載使用為前提，未上架 App Store。請遵守你所在地的法律，以及影片網站的使用條款。
