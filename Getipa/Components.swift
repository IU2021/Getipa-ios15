import SwiftUI

/// 彩色卡片配色：按仓库名稳定取色。
enum CardPalette {
    static let gradients: [[Color]] = [
        [.indigo, .purple],
        [.blue, .cyan],
        [.orange, .pink],
        [.green, .teal],
        [.red, .orange],
        [.purple, .pink],
        [.teal, .blue],
        [.brown, .orange],
    ]

    static func gradient(for key: String) -> LinearGradient {
        var hash = 0
        for scalar in key.unicodeScalars {
            hash = (hash &* 31) &+ Int(scalar.value)
        }
        let colors = gradients[abs(hash) % gradients.count]
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

enum LanguageColor {
    static func color(for language: String?) -> Color {
        switch language?.lowercased() {
        case "swift": return .orange
        case "objective-c", "objective-c++": return .blue
        case "kotlin": return .purple
        case "java": return .brown
        case "c": return .gray
        case "c++": return .pink
        case "python": return .yellow
        case "javascript": return .yellow
        case "typescript": return .blue
        case "go": return .cyan
        case "rust": return .orange
        case "dart": return .teal
        default: return .secondary
        }
    }
}

struct Badge: View {
    let text: String
    var color: Color = .accentColor

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

struct RepoAvatar: View {
    let urlString: String?
    let fallbackKey: String
    var size: CGFloat = 52

    var body: some View {
        Group {
            if let urlString, let url = URL(string: urlString) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        fallback
                    }
                }
            } else {
                fallback
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
    }

    private var fallback: some View {
        ZStack {
            CardPalette.gradient(for: fallbackKey)
            Image(systemName: "app.fill")
                .foregroundStyle(.white)
                .font(.system(size: size * 0.42))
        }
    }
}

/// 商店彩色卡片。
struct StoreCard: View {
    let item: StoreItem

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                RepoAvatar(urlString: item.repo.owner.avatarURL, fallbackKey: item.repo.fullName)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.repo.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text(item.repo.fullName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 10) {
                        Label(Format.stars(item.repo.stargazersCount), systemImage: "star.fill")
                            .foregroundStyle(.orange)
                        if let language = item.repo.language {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(LanguageColor.color(for: language))
                                    .frame(width: 8, height: 8)
                                Text(language)
                            }
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if item.isRecommended {
                    Image(systemName: "seal.fill")
                        .foregroundStyle(.orange)
                        .accessibilityLabel("少年歌行pro推荐")
                }
            }

            if let description = item.repo.description, !description.isEmpty {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if let note = item.recommendationNote {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "quote.opening")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("少年歌行pro推荐")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.orange)
                        Text(note)
                            .font(.subheadline)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            HStack(spacing: 6) {
                Badge(text: item.release.tagName, color: .indigo)
                if let asset = item.primaryAsset {
                    Badge(text: Format.fileSize(asset.size), color: .teal)
                }
                if item.ipaAssets.count > 1 {
                    Badge(text: "\(item.ipaAssets.count) 个 IPA", color: .purple)
                }
                if item.release.prerelease {
                    Badge(text: "预发布", color: .orange)
                }
                if let category = item.recommendationCategory {
                    Badge(text: category, color: .pink)
                }
                Spacer()
                Text(Format.date(item.release.publishedAt))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
                .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
        )
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(CardPalette.gradient(for: item.repo.fullName))
                .frame(width: 5)
                .padding(.vertical, 14)
                .padding(.leading, 0)
        }
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

/// 商店链路说明横幅（放在第一个卡片上方）。
struct TrackBanner: View {
    let icon: String
    let title: String
    let message: String
    let colors: [Color]

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
    }
}

/// 按 owner/repo 加载项目详情的中转视图：
/// 已下载/更新页只有仓库标识，先拉取仓库并验证 IPA，再进入 DetailView。
struct ProjectDetailLoaderView: View {
    let owner: String
    let repo: String
    let fullName: String

    @State private var item: StoreItem?
    @State private var errorMessage: String?
    @State private var isLoading = false

    var body: some View {
        Group {
            if let item {
                DetailView(item: item)
            } else if let errorMessage {
                VStack(spacing: 14) {
                    EmptyStateView(
                        icon: "exclamationmark.triangle",
                        title: "无法打开项目详情",
                        message: errorMessage
                    )
                    Button("重试") {
                        Task { await load() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
                .navigationTitle(repo)
                .navigationBarTitleDisplayMode(.inline)
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在加载 \(fullName)…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
                .navigationTitle(repo)
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task {
            if item == nil, !isLoading {
                await load()
            }
        }
    }

    @MainActor
    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let repository = try await GitHubAPI.shared.repository(owner: owner, repo: repo)
            if let loaded = try await GitHubAPI.shared.verifiedStoreItem(
                repo: repository,
                includePrerelease: AppSettings.shared.includePrerelease) {
                item = loaded
            } else {
                errorMessage = "\(fullName) 的最新 Release 没有 IPA 资产，已按规则过滤，无法打开版本下载详情。"
            }
        } catch is CancellationError {
            // 页面已离开，静默。
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
        }
    }
}
