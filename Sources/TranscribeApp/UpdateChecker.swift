import Foundation
import AppKit

/// Zero-dependency, opt-in GitHub Releases update checker (never runs automatically on launch).
@MainActor
final class UpdateChecker: ObservableObject {
    static let repoURL = URL(string: "https://github.com/msmr14/Transcribe")!
    static let latestReleaseAPI = URL(string: "https://api.github.com/repos/msmr14/Transcribe/releases/latest")!

    @Published private(set) var isChecking = false
    @Published private(set) var statusMessage: String?
    @Published private(set) var availableReleaseURL: URL?
    @Published private(set) var latestVersion: String?

    private struct GitHubRelease: Decodable {
        let tag_name: String
        let html_url: URL
    }

    nonisolated static func isNewer(remote: String, current: String) -> Bool {
        func parse(_ v: String) -> [Int] {
            let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
                .drop { $0 == "v" || $0 == "V" }
            let core = trimmed.split(separator: "-", maxSplits: 1).first ?? ""
            return core.split(separator: ".").map { Int($0) ?? 0 }
        }
        let r = parse(remote)
        let c = parse(current)
        let count = max(r.count, c.count)
        for i in 0..<count {
            let rv = i < r.count ? r[i] : 0
            let cv = i < c.count ? c[i] : 0
            if rv != cv { return rv > cv }
        }
        return false
    }

    func checkForUpdates(isRu: Bool) async {
        guard !isChecking else { return }
        isChecking = true
        statusMessage = nil
        availableReleaseURL = nil
        defer { isChecking = false }

        let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
        var req = URLRequest(url: Self.latestReleaseAPI, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Transcribe/\(current)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                statusMessage = isRu ? "Не удалось проверить обновления." : "Could not check for updates."
                return
            }
            if http.statusCode == 404 {
                statusMessage = isRu ? "У вас актуальная версия (\(current))." : "You're up to date (\(current))."
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                statusMessage = isRu ? "Ошибка GitHub API (\(http.statusCode))." : "GitHub API error (\(http.statusCode))."
                return
            }
            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            latestVersion = release.tag_name
            if Self.isNewer(remote: release.tag_name, current: current) {
                availableReleaseURL = release.html_url
                statusMessage = isRu
                    ? "Доступна новая версия \(release.tag_name)."
                    : "New version \(release.tag_name) is available."
            } else {
                statusMessage = isRu
                    ? "У вас актуальная версия (\(current))."
                    : "You're up to date (\(current))."
            }
        } catch {
            statusMessage = isRu
                ? "Нет соединения с GitHub."
                : "Could not reach GitHub."
        }
    }

    func openLatestRelease() {
        NSWorkspace.shared.open(availableReleaseURL ?? Self.repoURL.appendingPathComponent("releases"))
    }
}
