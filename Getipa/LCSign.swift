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
