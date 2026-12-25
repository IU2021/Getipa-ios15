<div align="center">

[简体中文](README.md) | [繁體中文](README.zh-Hant.md) | English

<img src="Getipa/Assets.xcassets/AppIcon.appiconset/AppIcon-180.png" alt="Getipa" width="128">

# Getipa

**A lightweight IPA store client for iOS**

Browse open-source GitHub projects that ship IPA assets · Download locally · Hand off to LCSign for signing and installing

[![Version](https://img.shields.io/github/v/release/sngxpro3/Getipa?style=for-the-badge&color=7c3aed)](https://github.com/sngxpro3/Getipa/releases)
[![Platform](https://img.shields.io/badge/iOS-16.0%2B-black?style=for-the-badge&logo=apple)](https://github.com/sngxpro3/Getipa)
[![License](https://img.shields.io/badge/License-Apache--2.0-blue?style=for-the-badge)](https://github.com/sngxpro3/Getipa)
[![Stars](https://img.shields.io/github/stars/sngxpro3/Getipa?style=for-the-badge&color=f59e0b)](https://github.com/sngxpro3/Getipa/stargazers)

Current version **v1.5.9 (41)** · Developer: **少年歌行pro** (WeChat official account)

> 📢 **Join the Telegram channel: [@sngxpost](https://t.me/sngxpost)**
> New IPAs, tools and tutorials; Getipa releases are announced there first.

</div>

---

## ✨ Features

| | Feature | Summary |
|---|---|---|
| 🔥 | **Hot Picks** | Ranked by GitHub heat, IPA-verified, no repeats per round |
| ⭐ | **少年歌行pro Picks** | Hand-picked list, remote manifest, instant local cache |
| 🔍 | **Search** | Only projects confirmed to ship an IPA |
| 📥 | **Local downloads** | Chunked parallel download + SHA256 verification |
| 🔔 | **Update monitoring** | Background checks with named notifications |
| 🛍️ | **Software sources** | AltSource JSON / webpage sniffing / direct IPA links |
| 🐾 | **Desktop pet store** | 229 characters to choose from |
| ⚡ | **Shortcuts centre** | One-tap iCloud shortcut cards |
| 🌐 | **Languages** | Simplified Chinese / Traditional Chinese / English, follows system by default |
| 💾 | **Config backup** | Export/import JSON, merge or overwrite restore, auto-snapshot before import |
| 📤 | **AltStore source export** | Turn monitored projects into a standard AltStore source file |
| 🔗 | **Online source** | One-tap fixed subscription link, auto-sync, no-login/Gist hosting |

- 🌐 **Languages** (v1.5.7): Simplified Chinese / Traditional Chinese / English, follows the system language by default; switch manually in Settings → Language, applies immediately. Main UI, store, detail, downloads, favourites/monitoring, search and core settings are covered; recommendation notes, source content and notifications are not translated yet. Japanese / Korean may be added later if needed.
- ⭐ **Picks cache** (v1.5.7): the full picks list is cached on disk — the page opens instantly from cache and updates silently in the background; pull to force a refresh; offline or rate-limited, the cached list stays.

## 🚀 Usage

1. The store has two tracks: **Hot Picks** (auto-filtered by GitHub heat) and **少年歌行pro Picks** (hand-picked).
2. On a project page, **Send to LCSign** hands the direct download link to LCSign, which downloads and imports it as a project; signing and installing happen in LCSign with your own certificate.
3. **Download locally** saves the IPA inside Getipa with SHA256 verification; later share it to LCSign from the Downloads tab.
4. Downloaded, favourited or handed-off projects are monitored automatically; new versions trigger a local notification and can be sent to LCSign in one tap from the Updates tab.
5. Getipa ships as an unsigned IPA; sign it with LCSign or a similar tool using your own developer certificate before installing. Minimum iOS 16.

## 📝 Changelog

### v1.5.9 (41)

- 🔗 **Online subscription source**: Settings → Backup & Restore gains "Create Online Subscription Link", hosting actively monitored projects at a fixed subscription link others can add in AltStore/SideStore/Getipa. It is mounted into your own source list automatically, with copy, share, and QR code
- ☁️ **Two hosting options**: no-login one-tap hosting by default (third-party free hosting; if it expires, a new link is created with a clear notice to re-share), or GitHub Gist via a Settings switch (reuses your keychain Token, checks the gist scope, secret Gist with a fixed raw link; old Gists are not deleted automatically). Switching hosting creates a new link and warns that the old one stops updating
- 🔄 **Auto-sync**: on returning to the foreground or opening Settings, content-fingerprint checks upload only when something changed; failures are shown in the status row with retry, and manual sync is available. With nothing exportable, the existing online source is left untouched
- 🔒 **Privacy**: the online source contains only apps and direct download links — no GitHub Token or personal settings — and its state is not part of config backups. The link is publicly reachable, so share it only with people you trust. Local AltStore source file export is unchanged

### v1.5.8 (40)

- 💾 **Config backup completed**: backup format v3, settings now include display acceleration, notification category toggles, and interface language (older v1/v2 backups still import); your GitHub Token never goes into a backup, and import never accepts credential fields
- 🔁 **Two import modes**: the import confirmation now offers Overwrite & Restore alongside Merge & Restore — merge keeps local-only entries; overwrite replaces monitoring, software sources, blocked projects, search history, and settings with the backup (local-only entries are cleared, settings missing from the backup reset to defaults, and Getipa's own monitoring is always kept)
- 🛟 **Auto-snapshot before import**: either mode first snapshots your current configuration to Documents (`Getipa-backup-before-import-<time>.json`); if the snapshot fails, the import is aborted. The result summary names the snapshot file, which you can import again to roll back
- 📤 **Export monitored projects as an AltStore source**: Settings → Backup & Restore gains "Export Monitored as AltStore Source", generating a standard AltStore/SideStore source JSON from actively monitored projects (top-level name/identifier/subtitle/tintColor/featuredApps, apps with a versions array plus legacy version/downloadURL fields). Source entries use their real Bundle ID/icon/screenshots; GitHub entries use the latest non-expired IPA link and a derived `com.getipa.<owner>.<repo>` identifier when no real Bundle ID is known. Entries with no usable link, an expired link, or a duplicate Bundle ID are skipped, and exported/skipped/derived counts are reported after the share sheet closes; with nothing exportable, no empty file is generated. The exported source can also be re-added in Getipa itself
- 🌐 **No new languages for now**: Japanese / Korean may come later if needed; this release stays Simplified Chinese / Traditional Chinese / English

### v1.5.7 (39)

- 🌐 **Languages, batch 1**: Simplified Chinese / Traditional Chinese / English UI, follows system language by default, manual switch in Settings → Language applies immediately (~400 high-frequency strings). Recommendation notes, source content, desktop pet, share-import pages and notifications are not translated yet; Japanese / Korean later if needed
- ⭐ **Picks local cache**: full list cached on disk, instant open from cache with silent background update; pull-to-refresh forces network; offline/rate-limit keeps the cache without clearing or nagging; verification of the 13 picks is now concurrent instead of serial
- 📖 **Multilingual README**: switch between Simplified Chinese / Traditional Chinese / English at the top of the README (Japanese / Korean later if needed)
- 🪞 **Mirror retest**: gh-proxy.net started returning an error page on 2026-12-21 and was replaced with gh.noki.icu (206, hash matches direct); gh-proxy.com and gh-proxy.org are fine

> Full version history (v1.5.6 and earlier) is kept in the [Simplified Chinese README](README.md#-更新日志).

## 🙏 Credits

Inspired by Komi Store's store-style browsing and asset filtering. Desktop-pet credits and upstream references are listed in the [Simplified Chinese README](README.md#-致谢与上游参考).

## ⚠️ Disclaimer

Not affiliated with GitHub, Komi Store or LCSign. All IPAs come from third-party developers' public GitHub releases; download and install at your own risk, and only install projects you trust.

## License

Apache-2.0
