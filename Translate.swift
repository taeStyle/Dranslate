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
    /// 모델 목록을 마지막으로 받은 때. 오래되면 앱이 다시 받는다.
    static var modelsCheckedAt: Date? {
        get { d.object(forKey: "modelsCheckedAt") as? Date }
        set { d.set(newValue, forKey: "modelsCheckedAt") }
    }
    static var modelsStale: Bool { Gemini.modelsStale(count: geminiModels.count, checkedAt: modelsCheckedAt, now: Date()) }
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

    static let timeoutMessage = T("Gemini 응답이 너무 늦어요. 구글 서버가 붐비는 것 같아요. 잠시 뒤 다시 하거나 애플 번역으로 보세요.",
                                  "Gemini is taking too long; Google's servers seem busy. Try again in a moment or use Apple Translation.")

    private static func networkError(_ error: Error) -> GeminiError {
        if let code = (error as? URLError)?.code, code == .timedOut || code == .cancelled {
            return GeminiError(message: timeoutMessage)
        }
        return GeminiError(message: T("인터넷에 연결되어 있지 않아 Gemini를 쓸 수 없어요.", "Can't reach Gemini. Check your internet connection."))
    }

    private static func send(_ r: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, resp) = try await URLSession.shared.data(for: r)
            return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
        } catch { throw networkError(error) }
    }

    /// 설정대로라면 쓸 모델.
    static var model: String { Gemini.resolve(choice: Prefs.geminiModel, available: Prefs.geminiModels) }

    /// 마지막 번역에 실제로 쓴 모델(늦어서 바꿨으면 바꾼 모델).
    @MainActor static var lastModel: String?

    /// 첫 글자가 이 안에 안 오면 서버가 붐비는 것으로 보고 다른 Flash-Lite 로 한 번 바꿔 보낸다.
    static let firstLimit: Duration = .seconds(12)

    /// -try 로 띄웠을 때 걸린 시간 따위를 출력한다(글 내용은 적지 않는다).
    static func log(_ s: String) { if CommandLine.arguments.contains("-try") { print("gemini: " + s); fflush(stdout) } }

    /// 한 모델로 해 본 결과. slow 면 다른 모델로 다시 보내 볼 만하다(아직 아무 글자도 안 보였다).
    private struct Attempt { var text: String?; var error: GeminiError?; var slow: Bool }

    /// 첫 글자가 왔는지, 기다리다 그만뒀는지. 두 작업이 함께 본다.
    private final class Watch: @unchecked Sendable {
        private let lock = NSLock()
        private var _got = false, _late = false
        var got: Bool { lock.withLock { _got } }
        var late: Bool { lock.withLock { _late } }
        func gotText() { lock.withLock { _got = true } }
        /// 아직 글자가 없으면 늦은 것으로 표시하고 true.
        func giveUp() -> Bool { lock.withLock { if _got { return false }; _late = true; return true } }
    }

    /// 번역문이 만들어지는 대로 조금씩 onText 로 보내고, 다 되면 전체를 돌려준다.
    /// 첫 글자가 늦거나 서버가 잠시 안 되면 다른 Flash-Lite 로 한 번 더 보낸다.
    /// replyTo 를 주면 그 메시지에 보낼 답장으로 보고 말투를 맞춘다.
    static func translate(_ text: String, to target: String, replyTo: String? = nil,
                          onText: @escaping @MainActor (String) -> Void) async throws -> String {
        guard let key, !key.isEmpty else {
            throw GeminiError(message: T("Gemini 키가 없어요. 설정에서 키를 넣어 주세요.", "No Gemini key yet. Add one in Settings."))
        }
        let model = model
        await MainActor.run { lastModel = model }
        let a = await attempt(model, key: key, text: text, target: target, replyTo: replyTo, onText: onText)
        try Task.checkCancellation()
        if a.slow, let other = Gemini.fallback(current: model, available: Prefs.geminiModels) {
            log("\(model) slow or busy, trying \(other)")
            await MainActor.run { lastModel = other }
            let b = await attempt(other, key: key, text: text, target: target, replyTo: replyTo, onText: onText)
            try Task.checkCancellation()
            if let t = b.text { return t }
            throw b.error!
        }
        if let t = a.text { return t }
        throw a.error!
    }

    /// 한 모델로 보내 본다. 첫 글자가 firstLimit 안에 안 오면 그만두고 slow 로 돌려준다.
    private static func attempt(_ model: String, key: String, text: String, target: String, replyTo: String?,
                                onText: @escaping @MainActor (String) -> Void) async -> Attempt {
        let watch = Watch()
        let work = Task { await send(model, key: key, text: text, target: target, replyTo: replyTo, watch: watch, onText: onText) }
        let dog = Task {
            try? await Task.sleep(for: firstLimit)
            if !Task.isCancelled, watch.giveUp() { work.cancel() }
        }
        let r = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel(); dog.cancel() }
        dog.cancel()
        return r
    }

    private static func send(_ model: String, key: String, text: String, target: String, replyTo: String?, watch: Watch,
                             onText: @escaping @MainActor (String) -> Void) async -> Attempt {
        let path = "models/\(model):streamGenerateContent?alt=sse"
        let clock = ContinuousClock.now
        func ms() -> Int { Int((ContinuousClock.now - clock) / .milliseconds(1)) }
        // 생각 단계가 길면 번역이 한참 늦게 뜬다. 가장 짧은 설정부터 보내고, 그 모델이 모르는 값이면 다음 것으로.
        // 통한 설정은 모델마다 기억해 둔다.
        let remembered = "thinking." + model
        var choices = Gemini.thinkingChoices
        if let i = UserDefaults.standard.object(forKey: remembered) as? Int, i < choices.count {
            choices = [choices[i]] + choices.enumerated().filter { $0.offset != i }.map(\.element)
        }
        var lastError = GeminiError(message: Gemini.errorMessage(status: 0, data: Data()))
        for choice in choices {
            let req = request(path, key: key, body: Gemini.body(text: text, target: target, thinking: choice, replyTo: replyTo))
            let bytes: URLSession.AsyncBytes, resp: URLResponse
            do { (bytes, resp) = try await URLSession.shared.bytes(for: req) } catch {
                log("\(model) no answer after \(ms()) ms")
                if watch.late { return Attempt(text: nil, error: GeminiError(message: timeoutMessage), slow: true) }
                return Attempt(text: nil, error: networkError(error), slow: (error as? URLError)?.code == .timedOut)
            }
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            log("\(model) thinking=\(choice ?? "none") status=\(status) headers=\(ms()) ms")
            if status != 200 {
                var body = Data()
                do { for try await b in bytes { body.append(b) } } catch {}
                lastError = GeminiError(message: Gemini.errorMessage(status: status, data: body))
                // 생각 설정을 모르는 모델: 다음 설정으로 다시 보낸다
                if status == 400, String(data: body, encoding: .utf8)?.lowercased().contains("think") == true { continue }
                // 서버가 붐비거나(503 등), 이 모델을 못 쓰거나(404), 이 모델의 한도를 다 썼으면(429, 한도는 모델마다 따로) 다른 모델로 넘겨 볼 만하다
                return Attempt(text: nil, error: lastError, slow: status == 404 || status == 429 || status >= 500)
            }
            if let i = Gemini.thinkingChoices.firstIndex(where: { $0 == choice }) { UserDefaults.standard.set(i, forKey: remembered) }
            var out = ""
            var finish: String?
            do {
                for try await line in bytes.lines where line.hasPrefix("data:") {
                    let data = Data(line.dropFirst(5).utf8)
                    finish = Gemini.finishReason(data) ?? finish
                    let piece = Gemini.chunk(data)
                    if piece.isEmpty { continue }
                    if out.isEmpty {
                        watch.gotText()
                        log("\(model) first text at \(ms()) ms")
                    }
                    out += piece
                    let now = out
                    await onText(now)
                }
            } catch {
                log("\(model) stream stopped after \(ms()) ms, \(out.count) chars")
                if out.isEmpty {
                    return Attempt(text: nil, error: watch.late ? GeminiError(message: timeoutMessage) : networkError(error), slow: watch.late)
                }
            }
            log("\(model) done at \(ms()) ms, \(out.count) chars, finish=\(finish ?? "-")")
            let t = out.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else {
                return Attempt(text: nil, error: GeminiError(message: T("Gemini가 번역문을 돌려주지 않았어요. 다시 해 보세요.", "Gemini returned no translation. Try again.")), slow: false)
            }
            return Attempt(text: t, error: nil, slow: false)
        }
        return Attempt(text: nil, error: lastError, slow: false)
    }

    /// 키가 맞는지 보고, 쓸 수 있는 모델 목록을 가져온다. 목록이 길면 다음 쪽도 받는다.
    static func check(key: String) async throws -> [String] {
        var pages: [Data] = []
        var token: String?
        for _ in 0..<5 {
            var path = "models?pageSize=1000"
            if let token { path += "&pageToken=" + (token.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? token) }
            var r = request(path, key: key)
            r.timeoutInterval = 20
            let (data, status) = try await send(r)
            guard status == 200 else { throw GeminiError(message: Gemini.errorMessage(status: status, data: data)) }
            pages.append(data)
            token = Gemini.nextPageToken(data)
            if token == nil { break }
        }
        return Gemini.usableModels(pages: pages)
    }

    /// 저장된 키로 모델 목록을 다시 받아 설정에 넣는다. 키가 없으면 nil.
    @discardableResult
    static func refreshModels() async throws -> [String]? {
        guard let key, !key.isEmpty else { return nil }
        let list = try await check(key: key)
        Prefs.geminiModels = list
        Prefs.modelsCheckedAt = Date()
        log("models: \(list.count) (\(list.joined(separator: ", ")))")
        return list
    }
}
