// 설정 값, 언어 알아내기, Gemini 연결, 키 보관.
import Foundation
import NaturalLanguage
import Security

enum Engine: String, CaseIterable, Identifiable {
    case apple, gemini
    var id: String { rawValue }
    var name: String { self == .apple ? T("애플 번역", "Apple Translation") : "Gemini" }
}

enum DragMode: String, CaseIterable, Identifiable {
    case button, instant, off
    var id: String { rawValue }
    var name: String {
        switch self {
        case .button: return T("옆에 번역 버튼 보이기", "Show a translate button")
        case .instant: return T("바로 번역 창 열기", "Open the translation right away")
        case .off: return T("아무것도 안 하기", "Do nothing")
        }
    }
}

/// 앱 설정. UserDefaults 에 둔다(Gemini 키만 키체인에).
enum Prefs {
    private static let d = UserDefaults.standard

    static var engine: Engine {
        get { d.string(forKey: "engine").flatMap(Engine.init) ?? .apple }
        set { d.set(newValue.rawValue, forKey: "engine") }
    }
    static var dragMode: DragMode {
        get { d.string(forKey: "dragMode").flatMap(DragMode.init) ?? .button }
        set { d.set(newValue.rawValue, forKey: "dragMode") }
    }
    /// "auto" 면 맥 언어를 따라간다.
    static var target: String {
        get { d.string(forKey: "target") ?? "auto" }
        set { d.set(newValue, forKey: "target") }
    }
    static var resolvedTarget: String {
        target == "auto" ? Languages.macDefault(Locale.preferredLanguages) : target
    }
    static var geminiModel: String {
        get { d.string(forKey: "geminiModel") ?? Gemini.auto }
        set { d.set(newValue, forKey: "geminiModel") }
    }
    static var geminiModels: [String] {
        get { d.stringArray(forKey: "geminiModels") ?? [] }
        set { d.set(newValue, forKey: "geminiModels") }
    }
    static var shortcut: Shortcut {
        get { d.data(forKey: "shortcut").flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } ?? .standard }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "shortcut") }
    }
    static var shortcutOn: Bool {
        get { d.object(forKey: "shortcutOn") as? Bool ?? true }
        set { d.set(newValue, forKey: "shortcutOn") }
    }
}

/// 글이 어떤 언어인지 맥에 들어 있는 언어 인식으로 알아낸다. 목록에 없는 언어면 nil.
func detectLanguage(_ text: String) -> String? {
    let r = NLLanguageRecognizer()
    r.processString(String(text.prefix(2000)))
    guard let l = r.dominantLanguage else { return nil }
    return Languages.normalize(l.rawValue)
}

// MARK: - 키 보관 (키체인)

enum Keychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: bundleID, kSecAttrAccount as String: account]
    }
    static func get(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ account: String, _ value: String?) {
        SecItemDelete(query(account) as CFDictionary)
        guard let v = value, !v.isEmpty else { return }
        var q = query(account)
        q[kSecValueData as String] = Data(v.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(q as CFDictionary, nil)
    }
}

// MARK: - Gemini 연결

struct GeminiError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum GeminiClient {
    static var key: String? { Keychain.get("gemini") }

    private static func request(_ path: String, key: String, body: Data? = nil) -> URLRequest {
        var r = URLRequest(url: URL(string: "\(Gemini.base)/\(path)")!)
        r.timeoutInterval = 45
        r.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        if let body {
            r.httpMethod = "POST"
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    private static func networkError(_ error: Error) -> GeminiError {
        if (error as? URLError)?.code == .timedOut {
            return GeminiError(message: T("Gemini 응답이 너무 늦어요. 설정에서 더 빠른 모델(Flash-Lite)을 고르거나 애플 번역으로 보세요.",
                                          "Gemini is taking too long. Pick a faster model (Flash-Lite) in Settings or use Apple Translation."))
        }
        return GeminiError(message: T("인터넷에 연결되어 있지 않아 Gemini를 쓸 수 없어요.", "Can't reach Gemini. Check your internet connection."))
    }

    private static func send(_ r: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, resp) = try await URLSession.shared.data(for: r)
            return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
        } catch { throw networkError(error) }
    }

    static var model: String { Gemini.resolve(choice: Prefs.geminiModel, available: Prefs.geminiModels) }

    /// 번역문이 만들어지는 대로 조금씩 onText 로 보내고, 다 되면 전체를 돌려준다.
    static func translate(_ text: String, to target: String, onText: @escaping @MainActor (String) -> Void) async throws -> String {
        guard let key, !key.isEmpty else {
            throw GeminiError(message: T("Gemini 키가 없어요. 설정에서 키를 넣어 주세요.", "No Gemini key yet. Add one in Settings."))
        }
        let model = model
        let path = "models/\(model):streamGenerateContent?alt=sse"
        // 생각 단계가 길면 번역이 한참 늦게 뜬다. 가장 짧은 설정부터 보내고, 그 모델이 모르는 값이면 다음 것으로.
        // 통한 설정은 모델마다 기억해 둔다.
        let remembered = "thinking." + model
        var choices = Gemini.thinkingChoices
        if let i = UserDefaults.standard.object(forKey: remembered) as? Int, i < choices.count {
            choices = [choices[i]] + choices.enumerated().filter { $0.offset != i }.map(\.element)
        }
        var lastError = GeminiError(message: Gemini.errorMessage(status: 0, data: Data()))
        for choice in choices {
            let req = request(path, key: key, body: Gemini.body(text: text, target: target, thinking: choice))
            let bytes: URLSession.AsyncBytes, resp: URLResponse
            do { (bytes, resp) = try await URLSession.shared.bytes(for: req) } catch { throw networkError(error) }
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if status != 200 {
                var body = Data()
                do { for try await b in bytes { body.append(b) } } catch {}
                lastError = GeminiError(message: Gemini.errorMessage(status: status, data: body))
                // 생각 설정을 모르는 모델: 다음 설정으로 다시 보낸다
                if status == 400, String(data: body, encoding: .utf8)?.lowercased().contains("think") == true { continue }
                throw lastError
            }
            if let i = Gemini.thinkingChoices.firstIndex(where: { $0 == choice }) { UserDefaults.standard.set(i, forKey: remembered) }
            var out = ""
            do {
                for try await line in bytes.lines where line.hasPrefix("data:") {
                    let piece = Gemini.chunk(Data(line.dropFirst(5).utf8))
                    if piece.isEmpty { continue }
                    out += piece
                    let now = out
                    await onText(now)
                }
            } catch { if out.isEmpty { throw networkError(error) } }
            let t = out.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else {
                throw GeminiError(message: T("Gemini가 번역문을 돌려주지 않았어요. 다시 해 보세요.", "Gemini returned no translation. Try again."))
            }
            return t
        }
        throw lastError
    }

    /// 키가 맞는지 보고, 쓸 수 있는 모델 목록을 가져온다.
    static func check(key: String) async throws -> [String] {
        let (data, status) = try await send(request("models?pageSize=200", key: key))
        guard status == 200 else { throw GeminiError(message: Gemini.errorMessage(status: status, data: data)) }
        return Gemini.usableModels(data)
    }
}
