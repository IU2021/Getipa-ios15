<div align="center">

[简体中文](README.md) | 繁體中文 | [English](README.en.md)

<img src="Getipa/Assets.xcassets/AppIcon.appiconset/AppIcon-180.png" alt="Getipa" width="128">

# Getipa

**輕量版 IPA 商店客戶端（iOS）**

商店化瀏覽 GitHub Release 中帶 IPA 的開源專案 · 本地下載 · 一鍵轉入 LCSign 簽名安裝

[![Version](https://img.shields.io/github/v/release/sngxpro3/Getipa?style=for-the-badge&color=7c3aed)](https://github.com/sngxpro3/Getipa/releases)
[![Platform](https://img.shields.io/badge/iOS-16.0%2B-black?style=for-the-badge&logo=apple)](https://github.com/sngxpro3/Getipa)
[![License](https://img.shields.io/badge/License-Apache--2.0-blue?style=for-the-badge)](https://github.com/sngxpro3/Getipa)
[![Stars](https://img.shields.io/github/stars/sngxpro3/Getipa?style=for-the-badge&color=f59e0b)](https://github.com/sngxpro3/Getipa/stargazers)

目前版本 **v1.5.9 (41)** · 開發者 **公眾號少年歌行pro**

> 📢 **歡迎加入少年歌行 Telegram 頻道：[@sngxpost](https://t.me/sngxpost)**
> 頻道持續更新 iOS 開源專案、IPA 分享、工具資訊與教學，Getipa 新版本第一時間發布。

</div>

---

## ✨ 功能

| | 功能 | 一句話 |
|---|---|---|
| 🔥 | **熱門精選** | 熱度篩選 + IPA 驗證，換一批不重複 |
| ⭐ | **少年歌行pro推薦** | 人工推薦，遠端清單即時更新，本地快取秒開 |
| 🔍 | **搜尋** | 只顯示確認有 IPA 的專案 |
| 📥 | **本地下載** | 分塊並行 + SHA256 校驗 |
| 🔔 | **更新監控** | 自動監控，背景檢查 + 通知點名 |
| 🛍️ | **軟體源** | AltSource / 網頁嗅探 / IPA 直鏈 |
| 🐾 | **桌寵商店** | 229 只形象自選 |
| ⚡ | **快捷指令中心** | iCloud 卡片一鍵新增 |
| 🌐 | **多語言** | 簡體中文 / 繁體中文 / English，預設跟隨系統 |
| 💾 | **設定備份** | 匯出/匯入 JSON，合併或全覆蓋還原，匯入前自動快照 |
| 📤 | **AltStore 源匯出** | 監控專案一鍵產生 AltStore 標準源檔案 |
| 🔗 | **線上訂閱源** | 一鍵產生固定訂閱連結，自動同步，免登入/Gist 雙託管 |

- 🌐 **多語言**（v1.5.7）：簡體中文 / 繁體中文 / English，預設跟隨系統語言；設定 → 語言可手動選擇，立即生效。覆蓋主介面、商店/推薦、詳情、下載、收藏/監控、搜尋與設定主幹；推薦語、軟體源內容與通知暫不翻譯。日語 / 韓語後續視需求再補。
- ⭐ **推薦本地快取**（v1.5.7）：完整推薦清單落盤快取，進頁先顯快取秒開、背景靜默更新；下拉強制重新整理；離線/限流保留快取不清空。

## 🚀 用法

1. 商店分「熱門精選」（按 GitHub 熱度自動篩選帶 IPA 的專案）與「少年歌行pro推薦」（人工推薦）兩條鏈路。
2. 點進專案後，「一鍵轉入 LCSign」會把下載直鏈交給 LCSign，由 LCSign 下載並匯入為專案；簽名與安裝在 LCSign 中用你自己的證書完成。
3. 「下載到本地」把 IPA 保存在 Getipa 內並做 SHA256 校驗，之後可在「已下載」透過分享面板轉入 LCSign。
4. 下載、收藏或轉入過的專案會自動監控更新，有新版發本地通知，也可在「更新」頁一鍵轉入新版。
5. 本 App 發布的是未簽名 IPA，需用 LCSign 等工具以自己的開發者證書簽名後安裝。最低 iOS 16。

## 📝 更新日誌

### v1.5.9 (41)

- 🔗 **線上訂閱源**：設定 → 備份與還原新增「產生線上訂閱連結」，把實際監控中的專案託管成固定訂閱連結，分享給別人即可在 AltStore/SideStore/Getipa 新增訂閱；產生後自動掛載到自己的軟體源列表（標記「我的線上源」），附複製、系統分享與 QR Code
- ☁️ **雙託管**：預設免登入一步產生（第三方免費託管，失效時自動重建並明確提示換連結）；設定開關可改用 GitHub Gist（複用鑰匙圈 Token 並驗證 gist 權限，secret Gist 固定 raw 連結，舊 Gist 不自動刪除）。切換託管產生新連結並提示舊連結停止更新
- 🔄 **自動同步**：App 回前景、進設定頁時按內容指紋判定同步，內容未變不上傳，失敗在狀態行標示原因可重試；也可手動立即同步。無可匯出專案時明確提示且不覆蓋已有線上源
- 🔒 **隱私邊界**：線上源只含 App 與下載直鏈，不含 GitHub Token 與個人設定，線上狀態不進設定備份；連結公開可達，請只分享給信任的人。本機匯出 AltStore 源檔案保留不變

### v1.5.8 (40)

- 💾 **設定備份補全**：備份格式升 v3，設定補齊展示加速、通知分類開關與介面語言（舊版 v1/v2 備份仍可匯入）；GitHub Token 永不進備份，匯入也不接受金鑰欄位
- 🔁 **匯入雙模式**：匯入確認新增「全覆蓋還原」與原有「合併還原」並列——合併保留本地獨有項目；全覆蓋以備份整體替換監控、軟體源、封鎖、搜尋歷史與設定（本地獨有項目清掉，備份缺失的設定重置為預設值，Getipa 自身監控始終保留、不會被舊備份打回去）
- 🛟 **匯入前自動快照**：兩種匯入方式都會先把目前設定快照到 Documents（`Getipa-backup-before-import-<時間>.json`），快照失敗中止匯入；結果摘要告知快照檔名，可用它再次匯入還原
- 📤 **監控專案匯出 AltStore 源**：設定 → 備份與還原新增「匯出監控為 AltStore 源」，實際監控中的專案產生 AltStore/SideStore 標準源 JSON（頂層 name/identifier/subtitle/tintColor/featuredApps，App 含 versions 陣列並相容舊格式 version/downloadURL）；軟體源項目回查真實 Bundle ID/圖示/截圖，GitHub 項目用未過期的最新 IPA 直鏈、無真實 Bundle ID 時用派生識別碼 `com.getipa.<owner>.<repo>`；無可用直鏈、直鏈已過期或 Bundle ID 重複的跳過，分享頁關閉後回報匯出/跳過/派生計數，無可匯出專案時明確提示不產生空檔案；匯出的源也可被 Getipa 自己重新新增
- 🌐 **語言暫不新增**：日語/韓語後續視需求再補，本版仍為簡體中文 / 繁體中文 / English

### v1.5.7 (39)

- 🌐 **多語言第一批**：新增簡體中文 / 繁體中文 / English 介面，預設跟隨系統語言，設定 → 語言可手動選擇並立即生效。覆蓋主介面、商店/推薦、詳情、下載、收藏/監控、搜尋與設定主幹等高頻介面（約 400 條文案）；推薦語、軟體源內容、桌寵、分享匯入頁與通知暫不翻譯，日語/韓語後續視需求再補
- ⭐ **少年歌行pro推薦本地快取**：完整推薦清單落盤快取，進頁先顯快取秒開、背景靜默更新有變化才替換；下拉重新整理強制聯網；斷網/限流保留快取不清空、不打擾；13 項驗證由串行改並行，背景更新更快
- 📖 **README 多語言**：主頁頂部可切換簡體中文 / 繁體中文 / English，各語言獨立頁面互跳（日語/韓語後續視需求）
- 🪞 **鏡像複測**：2026-12-21 實測 gh-proxy.net 返回錯誤頁已失效，替換為 gh.noki.icu（206、內容雜湊與直連一致）；gh-proxy.com、gh-proxy.org 正常

> 完整版本歷史（v1.5.6 及更早）保留在[簡體中文 README](README.md#-更新日志)。

## 🙏 致謝與上游參考

靈感參考 Komi Store 的商店化瀏覽與資產篩選思路。桌寵致謝與上游參考見[簡體中文 README](README.md#-致谢与上游参考)。

## ⚠️ 免責聲明

與 GitHub、Komi Store、LCSign 無隸屬關係。所有 IPA 均來自第三方開發者在 GitHub 的公開發布，下載與安裝風險自擔，請只安裝你信任的專案。

## 開源協議

Apache-2.0
