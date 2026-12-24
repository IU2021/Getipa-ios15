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

目前版本 **v1.5.7 (39)** · 開發者 **公眾號少年歌行pro**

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

- 🌐 **多語言**（v1.5.7）：簡體中文 / 繁體中文 / English，預設跟隨系統語言；設定 → 語言可手動選擇，立即生效。覆蓋主介面、商店/推薦、詳情、下載、收藏/監控、搜尋與設定主幹；推薦語、軟體源內容與通知暫不翻譯。日語 / 韓語下一批補齊。
- ⭐ **推薦本地快取**（v1.5.7）：完整推薦清單落盤快取，進頁先顯快取秒開、背景靜默更新；下拉強制重新整理；離線/限流保留快取不清空。

## 🚀 用法

1. 商店分「熱門精選」（按 GitHub 熱度自動篩選帶 IPA 的專案）與「少年歌行pro推薦」（人工推薦）兩條鏈路。
2. 點進專案後，「一鍵轉入 LCSign」會把下載直鏈交給 LCSign，由 LCSign 下載並匯入為專案；簽名與安裝在 LCSign 中用你自己的證書完成。
3. 「下載到本地」把 IPA 保存在 Getipa 內並做 SHA256 校驗，之後可在「已下載」透過分享面板轉入 LCSign。
4. 下載、收藏或轉入過的專案會自動監控更新，有新版發本地通知，也可在「更新」頁一鍵轉入新版。
5. 本 App 發布的是未簽名 IPA，需用 LCSign 等工具以自己的開發者證書簽名後安裝。最低 iOS 16。

## 📝 更新日誌

### v1.5.7 (39)

- 🌐 **多語言第一批**：新增簡體中文 / 繁體中文 / English 介面，預設跟隨系統語言，設定 → 語言可手動選擇並立即生效。覆蓋主介面、商店/推薦、詳情、下載、收藏/監控、搜尋與設定主幹等高頻介面（約 400 條文案）；推薦語、軟體源內容、桌寵、分享匯入頁與通知暫不翻譯，日語/韓語下一批補齊
- ⭐ **少年歌行pro推薦本地快取**：完整推薦清單落盤快取，進頁先顯快取秒開、背景靜默更新有變化才替換；下拉重新整理強制聯網；斷網/限流保留快取不清空、不打擾；13 項驗證由串行改並行，背景更新更快
- 📖 **README 多語言**：主頁頂部可切換簡體中文 / 繁體中文 / English，各語言獨立頁面互跳（日語/韓語隨下一批）
- 🪞 **鏡像複測**：2026-12-21 實測 gh-proxy.net 返回錯誤頁已失效，替換為 gh.noki.icu（206、內容雜湊與直連一致）；gh-proxy.com、gh-proxy.org 正常

> 完整版本歷史（v1.5.6 及更早）保留在[簡體中文 README](README.md#-更新日志)。

## 🙏 致謝與上游參考

靈感參考 Komi Store 的商店化瀏覽與資產篩選思路。桌寵致謝與上游參考見[簡體中文 README](README.md#-致谢与上游参考)。

## ⚠️ 免責聲明

與 GitHub、Komi Store、LCSign 無隸屬關係。所有 IPA 均來自第三方開發者在 GitHub 的公開發布，下載與安裝風險自擔，請只安裝你信任的專案。

## 開源協議

Apache-2.0
