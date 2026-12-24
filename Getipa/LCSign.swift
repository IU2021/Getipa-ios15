import SwiftUI
import UIKit

/// LCSign 联动。
/// LCSign 注册了 loadcontroller:// scheme：
/// loadcontroller://import?url=<http(s)链接>&name=<文件名>&sha256=<64位hex>
/// LCSign 会自行下载并把 .ipa/.tipa 导入为新项目（不自动签名/安装，
/// 签名与安装在 LCSign 内完成）。本地文件不能走 import（拒绝 file://），
/// 已下载文件改走系统分享面板「在 LCSign 中打开」。
enum LCSign {
    static var isInstalled: Bool {
        guard let url = URL(string: "loadcontroller://") else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    /// 一键转入：把资产直链交给 LCSign 下载导入。
    /// 镜像开启时 url 套镜像，sha256 校验兜底。
    @MainActor
    static func importAsset(_ asset: GHAsset) {
        let effectiveURL = AppSettings.shared.mirrored(asset.browserDownloadURL)
        guard let url = LCSignURLBuilder.importURL(
            downloadURL: effectiveURL,
            fileName: asset.name,
            sha256Hex: asset.sha256Hex
        ) else { return }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    /// 通用导入（软件源等非 GitHub 资产用）：与 importAsset 同逻辑，
    /// 但镜像只对 github.com 链接套用——镜像站是 GitHub 加速前缀，
    /// 套到第三方直链上只会拼出无效地址，故非 GitHub 链接原样传入。
    /// forceMirror 为源级「下载走镜像」：不看全局开关、填了前缀就套。
    @MainActor
    static func importURLString(_ urlString: String, fileName: String,
                                sha256Hex: String?, forceMirror: Bool = false) {
        let host = URL(string: urlString)?.host?.lowercased() ?? ""
        let isGitHub = host == "github.com" || host.hasSuffix(".github.com")
        let effectiveURL: String
        if isGitHub && forceMirror && AppSettings.shared.hasMirrorPrefix {
            effectiveURL = AppSettings.shared.mirroredWithPrefix(urlString)
        } else if isGitHub {
            effectiveURL = AppSettings.shared.mirrored(urlString)
        } else {
            effectiveURL = urlString
        }
        guard let url = LCSignURLBuilder.importURL(
            downloadURL: effectiveURL,
            fileName: fileName,
            sha256Hex: sha256Hex
        ) else { return }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    /// 更新页用：按记录的最新资产信息转入。
    @MainActor
    static func importTrackedUpdate(_ item: TrackedItem) {
        guard let urlString = item.latestAssetURL,
              let name = item.latestAssetName else { return }
        let effectiveURL = AppSettings.shared.mirrored(urlString)
        guard let url = LCSignURLBuilder.importURL(
            downloadURL: effectiveURL,
            fileName: name,
            sha256Hex: item.latestDigest
        ) else { return }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }
}

/// 系统分享面板（已下载文件转入 LCSign / 存到「文件」等）。
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}
