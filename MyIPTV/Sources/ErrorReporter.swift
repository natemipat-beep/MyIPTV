import Foundation
import UIKit

/// Sends error reports as GitHub issues to the developer's public repository.
/// Everything is scrubbed (login, server, API keys, tokens) before it leaves the device.
enum ErrorReporter {
    static let keyStorage = "github.reportToken"
    static let autoSendKey = "reports.autoSend"
    static let lastAutoKey = "reports.lastAuto"
    /// The ad detector of the player on screen (set by the detector itself); manual reports include its heat map.
    @MainActor static weak var activeDetector: LogoAdDetector?
    private static let issuesURL = "https://api.github.com/repos/natemipat-beep/MyIPTV/issues"

    struct ReportError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: Token (Keychain)

    static var token: String {
        get { (Keychain.string(keyStorage) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        set {
            let value = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty { Keychain.delete(keyStorage) } else { Keychain.set(value, for: keyStorage) }
        }
    }

    static var hasToken: Bool { !token.isEmpty }

    static var autoSendEnabled: Bool {
        UserDefaults.standard.object(forKey: autoSendKey) as? Bool ?? true
    }

    // MARK: Automatic reports

    /// Called when a focus watchdog recovers. Respects the setting, the token and a 1 report/hour throttle.
    @MainActor
    static func autoReport(reason: String, model: AppModel) {
        guard autoSendEnabled, hasToken else { return }
        let defaults = UserDefaults.standard
        let last = defaults.double(forKey: lastAutoKey)
        let now = Date().timeIntervalSince1970
        guard last == 0 || now - last >= 3600 || last > now else { return }
        defaults.set(now, forKey: lastAutoKey)
        Task { @MainActor in
            let result = await send(title: "Auto report: \(reason)", reason: reason, model: model)
            if case .failure(let error) = result {
                model.log("Report not sent: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Sending

    @MainActor
    static func send(title: String, reason: String, model: AppModel, extraLines: [String] = []) async -> Result<URL, Error> {
        let token = Self.token
        guard !token.isEmpty else { return .failure(ReportError(message: tr("No GitHub key", "Pas de clé GitHub"))) }

        let secrets = secretValues(model: model, token: token)
        var body = scrub(buildBody(reason: reason, model: model, extraLines: extraLines), secrets: secrets)
        // The heat map holds no secrets: added after scrubbing so the ASCII art is not mangled.
        if reason.hasPrefix("Manual"), let detector = activeDetector {
            body += "\n\n## Ad detection\n" + detector.diagnosticsLine
                + "\n\n```text\n" + detector.heatmapReport() + "\n```"
        } else if reason.hasPrefix("Manual"), let last = LogoAdDetector.lastHeatmap {
            body += "\n\n## Ad detection (last run, no player open)\n```text\n" + last + "\n```"
        }
        let safeTitle = String(scrub(title, secrets: secrets).prefix(200))

        do {
            var (status, data) = try await post(title: safeTitle, body: body, labels: ["app-report"], token: token)
            if status == 422 || status == 403 {
                (status, data) = try await post(title: safeTitle, body: body, labels: nil, token: token)
            }
            if status == 201,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let link = json["html_url"] as? String, let url = URL(string: link) {
                return .success(url)
            }
            var detail = "HTTP \(status)"
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let message = json["message"] as? String {
                detail += ": " + scrub(message, secrets: secrets)
            }
            return .failure(ReportError(message: detail))
        } catch {
            return .failure(ReportError(message: scrub(error.localizedDescription, secrets: secrets)))
        }
    }

    /// Issue number from an issue URL (".../issues/123").
    static func issueNumber(_ url: URL) -> String { url.lastPathComponent }

    private static func post(title: String, body: String, labels: [String]?, token: String) async throws -> (Int, Data) {
        guard let url = URL(string: issuesURL) else { throw ReportError(message: "Bad URL") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("MyIPTV-App", forHTTPHeaderField: "User-Agent")
        var payload: [String: Any] = ["title": title, "body": body]
        if let labels { payload["labels"] = labels }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    // MARK: Body

    @MainActor
    private static func buildBody(reason: String, model: AppModel, extraLines: [String]) -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let device = UIDevice.current
        let date = ISO8601DateFormatter()
        date.timeZone = .current
        date.formatOptions = [.withInternetDateTime, .withTimeZone]

        var lines: [String] = []
        lines.append("## Report")
        lines.append("- **Reason:** \(reason)")
        lines.append("- **App:** \(version) (build \(build))")
        lines.append("- **tvOS:** \(device.systemVersion)")
        lines.append("- **Device:** \(device.model)")
        lines.append("- **Date:** \(date.string(from: Date()))")
        lines.append("- **Language:** \(Locale.current.identifier)")
        lines.append("- **Top Shelf:** \(TopShelfPublisher.statusText)")
        if !extraLines.isEmpty {
            lines.append("")
            lines.append("## Details")
            lines.append(contentsOf: extraLines.map { "- \($0)" })
        }
        lines.append("")
        lines.append("## Last log lines (newest first)")
        lines.append("```")
        lines.append(contentsOf: model.logLines.prefix(50))
        lines.append("```")
        return lines.joined(separator: "\n")
    }

    // MARK: Scrubbing

    @MainActor
    private static func secretValues(model: AppModel, token: String) -> [(String, String)] {
        var list: [(String, String)] = []
        if let c = model.credentials {
            let server = c.server.trimmingCharacters(in: .whitespacesAndNewlines)
            list.append((server, "<server>"))
            if let url = c.baseURL {
                list.append((url.absoluteString, "<server>"))
                if let host = url.host { list.append((host, "<server>")) }
            }
            list.append((c.username, "<user>"))
            list.append((c.password, "<password>"))
        }
        list.append((TMDBService.apiKey, "<tmdb-key>"))
        list.append((ClaudeSearch.apiKey, "<claude-key>"))
        list.append((token, "<github-token>"))
        // Longest first, so a full URL is replaced before its host.
        return list.filter { !$0.0.isEmpty }.sorted { $0.0.count > $1.0.count }
    }

    static func scrub(_ text: String, secrets: [(String, String)]) -> String {
        var out = text
        for (value, placeholder) in secrets {
            out = out.replacingOccurrences(of: value, with: placeholder, options: .caseInsensitive)
        }
        let patterns: [(String, String)] = [
            ("(?i)([?&;]username=)[^&\\s\"'<>]*", "$1<user>"),
            ("(?i)([?&;]password=)[^&\\s\"'<>]*", "$1<password>"),
            ("(?i)/(live|movie|series)/[^/\\s\"'<>]+/[^/\\s\"'<>]+/", "/$1/<user>/<password>/"),
            ("\\b[0-9a-fA-F]{32,}\\b", "<token>"),
            ("[A-Za-z0-9+/_\\-]{32,}={0,2}", "<token>"),
        ]
        for (pattern, template) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out),
                                                 withTemplate: template)
        }
        return out
    }
}
