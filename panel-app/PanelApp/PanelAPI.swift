import Foundation

enum PanelError: Error {
    case noToken
    case unreachable
    case badStatus(Int)
    /// The agent answered with an error body carrying its own
    /// human-readable text — surface it to the user as-is.
    case serverError(String)
    case badData
}

/// Talks to panel-agent on the Kali laptop.
/// Base URLs are tried in order: Tailscale first, then the home LAN address.
struct PanelAPI {
    static let baseURLs = [
        "http://100.127.90.98:8790",
        "http://192.168.0.110:8790"
    ]

    private func session() -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 7
        config.timeoutIntervalForResource = 10
        return URLSession(configuration: config)
    }

    private func makeRequest(base: String, path: String, method: String, token: String, body: Data?) -> URLRequest? {
        guard let url = URL(string: base + path) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(token, forHTTPHeaderField: "X-Token")
        if let body = body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    /// GET /status — tries each base URL until one answers.
    func fetchStatus() async throws -> PanelStatus {
        guard let token = KeychainStore.loadToken(), !token.isEmpty else {
            throw PanelError.noToken
        }
        var lastError: Error = PanelError.unreachable
        for base in Self.baseURLs {
            guard let request = makeRequest(base: base, path: "/status", method: "GET", token: token, body: nil) else {
                continue
            }
            do {
                let (data, response) = try await session().data(for: request)
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    lastError = PanelError.badStatus(http.statusCode)
                    continue
                }
                let decoded = try JSONDecoder().decode(PanelStatus.self, from: data)
                return decoded
            } catch let error as PanelError {
                lastError = error
            } catch is DecodingError {
                lastError = PanelError.badData
            } catch {
                lastError = PanelError.unreachable
            }
        }
        throw lastError
    }

    /// POST /action — {action: "sleep"|"off"|"sleepuntil", arg: "HH:MM"},
    /// or {action: "display_off"|"display_on"} for the Kali monitor.
    /// The power actions run after a ~2 s delay, so a 200 there means
    /// "accepted", and the device may vanish right after. The display
    /// actions are instant and the device stays reachable.
    func perform(action: String, arg: String?) async throws {
        guard let token = KeychainStore.loadToken(), !token.isEmpty else {
            throw PanelError.noToken
        }
        var payload: [String: String] = ["action": action]
        if let arg = arg {
            payload["arg"] = arg
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        var lastError: Error = PanelError.unreachable
        for base in Self.baseURLs {
            guard let request = makeRequest(base: base, path: "/action", method: "POST", token: token, body: body) else {
                continue
            }
            do {
                let (data, response) = try await session().data(for: request)
                if let http = response as? HTTPURLResponse {
                    if http.statusCode == 200 {
                        return
                    }
                    if let text = Self.errorText(from: data) {
                        lastError = PanelError.serverError(text)
                    } else {
                        lastError = PanelError.badStatus(http.statusCode)
                    }
                } else {
                    return
                }
            } catch {
                lastError = PanelError.unreachable
            }
        }
        throw lastError
    }

    /// Best-effort extraction of a human error line from an error
    /// response body: a JSON object's error/detail/message string,
    /// or a short plain-text body. Nil when nothing usable is there.
    private static func errorText(from data: Data) -> String? {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["error", "detail", "message"] {
                if let s = obj[key] as? String,
                   !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return s
                }
            }
        }
        if let s = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !s.isEmpty, s.count <= 200 {
            return s
        }
        return nil
    }
}
