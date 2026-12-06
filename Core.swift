// 화면과 상관없는 계산들. 테스트에서도 그대로 쓴다.
// 언어 목록, 번역 창의 크기와 위치, 단축키 표시, Gemini 요청과 응답.
import Foundation
import CoreGraphics

let appName = "Dranslate"
let bundleID = "net.itchworks.dranslate"

// MARK: - 언어

enum Languages {
    /// 번역할 언어로 고를 수 있는 언어. 애플 번역이 지원하는 언어와 같다.
    static let codes = ["ko", "en", "ja", "zh-Hans", "zh-Hant", "es", "fr", "de", "it", "pt",
                        "ru", "vi", "th", "id", "ar", "hi", "tr", "pl", "nl", "uk"]

    /// 그 언어의 이름을 화면 언어(ui)로 쓴다. 예: ui 가 "ko" 면 en → "영어".
    static func name(_ code: String, ui: String) -> String {
        Locale(identifier: ui).localizedString(forIdentifier: code) ?? code
    }

    /// AI 에게 보낼 때 쓰는 영어 이름.
    static func englishName(_ code: String) -> String { name(code, ui: "en") }

    /// "en-US", "zh-TW", "pt-BR" 같은 이름을 위 목록의 이름으로 바꾼다. 목록에 없으면 nil.
    static func normalize(_ id: String) -> String? {
        let l = id.replacingOccurrences(of: "_", with: "-").lowercased()
        if l.hasPrefix("zh") {
            return (l.contains("hant") || l.hasSuffix("-tw") || l.hasSuffix("-hk") || l.hasSuffix("-mo")) ? "zh-Hant" : "zh-Hans"
        }
        let base = String(l.split(separator: "-").first ?? "")
        return codes.first { $0 == base }
    }

    /// 맥 언어 설정 순서대로 보고, 목록에 있는 첫 언어. 없으면 영어.
    static func macDefault(_ preferred: [String]) -> String {
        preferred.lazy.compactMap(normalize).first ?? "en"
    }

    /// 고른 글이 이미 번역할 언어로 쓰여 있으면, 그대로 보여 주는 대신 다른 언어로 옮긴다.
    /// 한국어 맥에서 한국어 글을 고르면 영어로, 영어 글을 영어로 옮기려 하면 맥 언어(그것도 영어면 한국어)로.
    static func effectiveTarget(source: String?, target: String, mac: String) -> String {
        guard let s = source, s == target else { return target }
        if target != "en" { return "en" }
        return mac != "en" ? mac : "ko"
    }
}

// MARK: - 번역 창의 크기와 위치 (macOS 좌표: 왼쪽 아래가 0)

enum Placement {
    /// 창은 가로와 세로 모두 화면의 30% 를 넘지 않는다. 다만 버튼이 들어갈 만큼은 둔다.
    static func maxSize(screen: CGRect) -> CGSize {
        CGSize(width: max(360, (screen.width * 0.3).rounded()),
               height: max(200, (screen.height * 0.3).rounded()))
    }

    /// 글의 길이에 맞춘 창 크기. textWidth 는 한 줄로 늘어놓았을 때의 너비,
    /// textHeight(w) 는 너비 w 로 줄을 바꿨을 때의 높이, chrome 은 글 바깥(위 막대, 여백)의 높이.
    static func size(textWidth: CGFloat, textHeight: (CGFloat) -> CGFloat,
                     chrome: CGFloat, padding: CGFloat, screen: CGRect) -> CGSize {
        let m = maxSize(screen: screen)
        // 한 줄이 너무 길면 읽기 힘들어서, 화면이 넓어도 480pt 쯤에서 줄을 바꾼다
        let w = min(max(360, ceil(textWidth) + padding * 2 + 4), min(m.width, 480))
        let h = min(ceil(textHeight(w - padding * 2)) + chrome, m.height)
        return CGSize(width: w, height: max(h, 120))
    }

    /// 고른 글 바로 옆에 창을 둔다.
    /// 글이 화면 오른쪽 3분의 1 에 있으면 글의 왼쪽에, 왼쪽이나 가운데면 오른쪽에 둔다.
    /// 그쪽에 자리가 없으면 반대쪽, 그래도 없으면 글 아래나 위에 둔다.
    /// 고른 글이 너무 커서 어디에도 자리가 없으면 마우스(pointer) 바로 옆에 둔다. 화면 밖으로는 나가지 않는다.
    static func origin(size: CGSize, beside rawSel: CGRect, pointer: CGPoint? = nil, screen: CGRect, gap: CGFloat = 10) -> CGPoint {
        func clamp(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(max(p.x, screen.minX), screen.maxX - size.width),
                    y: min(max(p.y, screen.minY), screen.maxY - size.height))
        }
        // 화면 밖으로 이어지는 부분(스크롤해서 안 보이는 곳)은 빼고 본다
        let seen = rawSel.intersection(screen)
        guard !seen.isNull, seen.width > 0 || seen.height > 0 else {
            let p = pointer ?? CGPoint(x: screen.midX, y: screen.midY)
            return clamp(CGPoint(x: p.x + gap * 2, y: p.y - gap * 2 - size.height))
        }
        let sel = seen
        let preferLeft = sel.midX > screen.minX + screen.width * 2 / 3
        let rightX = sel.maxX + gap
        let leftX = sel.minX - gap - size.width
        let fitsRight = rightX + size.width <= screen.maxX
        let fitsLeft = leftX >= screen.minX
        // 창의 윗변을 글의 윗변에 맞춘다
        let y = min(max(sel.maxY - size.height, screen.minY), screen.maxY - size.height)
        if preferLeft ? fitsLeft : fitsRight { return CGPoint(x: preferLeft ? leftX : rightX, y: y) }
        if preferLeft ? fitsRight : fitsLeft { return CGPoint(x: preferLeft ? rightX : leftX, y: y) }
        let x = min(max(sel.minX, screen.minX), screen.maxX - size.width)
        let below = sel.minY - gap - size.height
        if below >= screen.minY { return CGPoint(x: x, y: below) }
        let above = sel.maxY + gap
        if above + size.height <= screen.maxY { return CGPoint(x: x, y: above) }
        // 고른 글이 화면을 거의 다 덮는다: 글 위에 겹치더라도 마우스 옆, 글을 끝낸 곳 근처에 둔다
        let p = pointer ?? CGPoint(x: sel.maxX, y: sel.minY)
        var px = p.x + gap * 2
        if px + size.width > screen.maxX { px = p.x - gap * 2 - size.width }
        var py = p.y - gap * 2 - size.height
        if py < screen.minY { py = p.y + gap * 2 }
        return clamp(CGPoint(x: px, y: py))
    }

    /// 손쉬운 사용 기능이 주는 사각형(왼쪽 위가 0)을 macOS 좌표(왼쪽 아래가 0)로 바꾼다.
    static func flip(_ r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }
}

// MARK: - 단축키

struct Shortcut: Codable, Equatable {
    /// 키 자리 번호(가상 키 코드)와 Carbon 보조 키 값.
    var keyCode: UInt32
    var mods: UInt32
    /// 화면에 보일 키 이름. 예: "E"
    var key: String

    static let cmd: UInt32 = 256, shift: UInt32 = 512, option: UInt32 = 2048, control: UInt32 = 4096

    /// 기본은 ⌃⌘E. macOS 가 이미 쓰는 ⌘ 조합(⌃⌘D 사전, ⌃⌘F 전체 화면, ⌃⌘Q 잠금 등)을 피했다.
    static let standard = Shortcut(keyCode: 14, mods: control | cmd, key: "E")

    var display: String {
        var s = ""
        if mods & Shortcut.control != 0 { s += "⌃" }
        if mods & Shortcut.option != 0 { s += "⌥" }
        if mods & Shortcut.shift != 0 { s += "⇧" }
        if mods & Shortcut.cmd != 0 { s += "⌘" }
        return s + key
    }

    /// ⌃, ⌥, ⌘ 가운데 하나는 있어야 한다. ⇧ 만으로는 글자를 칠 때 겹친다.
    var isUsable: Bool { mods & (Shortcut.cmd | Shortcut.option | Shortcut.control) != 0 }

    /// macOS 가 이미 쓰는 조합이면 그 쓰임새를 알려 준다.
    var systemUse: String? {
        let c = Shortcut.cmd, s = Shortcut.shift, o = Shortcut.option, ct = Shortcut.control
        let taken: [(UInt32, String, String, String)] = [
            (ct | c, "Q", "화면 잠금", "Lock Screen"), (ct | c, "F", "전체 화면", "Full screen"),
            (ct | c, "D", "사전에서 찾아보기", "Look Up"), (ct | c, "Space", "이모티콘", "Emoji & Symbols"),
            (c, "Space", "Spotlight", "Spotlight"), (c, "Tab", "앱 바꾸기", "App Switcher"),
            (c | s, "3", "화면 찍기", "Screenshot"), (c | s, "4", "화면 찍기", "Screenshot"),
            (c | s, "5", "화면 찍기", "Screenshot"), (o | c, "D", "Dock 가리기", "Hide Dock"),
            (o | c, "Esc", "강제 종료", "Force Quit"), (c, "Q", "앱 종료", "Quit"),
            (c, "W", "창 닫기", "Close window"), (c, "C", "복사", "Copy"), (c, "V", "붙여 넣기", "Paste"),
            (c, "X", "오려 두기", "Cut"), (c, "Z", "실행 취소", "Undo"), (c, "A", "전체 선택", "Select All"),
            (c, "H", "가리기", "Hide"), (c, "M", "창 작게", "Minimize"),
        ]
        return taken.first { $0.0 == mods && $0.1 == key }.map { T($0.2, $0.3) }
    }
}

// MARK: - Gemini

enum Gemini {
    /// 모델을 따로 고르지 않으면(auto) 가장 빠른 Flash-Lite 를 쓴다. 목록을 아직 못 받았으면 이 이름을 쓴다.
    static let defaultModel = "gemini-flash-latest"
    static let auto = "auto"
    static let base = "https://generativelanguage.googleapis.com/v1beta"
    static let keyPage = "https://aistudio.google.com/apikey"

    static func instruction(target: String) -> String {
        let lang = Languages.englishName(target)
        return """
        You are a translator. Translate the user's text into \(lang). \
        Reply with the translation only: no notes, no quotes, no explanation. \
        Keep line breaks, lists, numbers, code, URLs and proper names as they are.
        """
    }

    /// 생각(thinking)을 가장 짧게 하는 설정. 모델마다 받는 값이 달라서 앞에서부터 차례로 시도한다.
    /// nil 은 설정을 아예 보내지 않는 것.
    static let thinkingChoices: [String?] = ["minimal", "low", nil]

    static func body(text: String, target: String, thinking: String?) -> Data {
        var config: [String: Any] = ["temperature": 0.2]
        if let thinking { config["thinkingConfig"] = ["thinkingLevel": thinking] }
        let json: [String: Any] = [
            "systemInstruction": ["parts": [["text": instruction(target: target)]]],
            "contents": [["role": "user", "parts": [["text": text]]]],
            "generationConfig": config,
        ]
        return (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
    }

    /// 스트리밍 응답 한 조각(data: 줄)에서 글자만 꺼낸다. 앞뒤 빈칸도 그대로 둔다.
    static func chunk(_ data: Data) -> String {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let c = (o["candidates"] as? [[String: Any]])?.first,
              let parts = (c["content"] as? [String: Any])?["parts"] as? [[String: Any]] else { return "" }
        return parts.filter { ($0["thought"] as? Bool) != true }.compactMap { $0["text"] as? String }.joined()
    }

    /// 설정에서 고른 모델. auto 면 목록에서 가장 새 Flash-Lite(가장 빠름), 없으면 가장 새 Flash.
    static func resolve(choice: String, available: [String]) -> String {
        if choice != auto { return choice }
        let stable = available.filter { !$0.contains("latest") }
        return stable.first { $0.contains("flash-lite") } ?? stable.first ?? defaultModel
    }

    /// 응답에서 번역문만 꺼낸다. 생각 과정(thought)은 뺀다.
    static func parse(_ data: Data) -> String? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let c = (o["candidates"] as? [[String: Any]])?.first,
              let parts = (c["content"] as? [String: Any])?["parts"] as? [[String: Any]] else { return nil }
        let s = parts.filter { ($0["thought"] as? Bool) != true }.compactMap { $0["text"] as? String }.joined()
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// 모델 목록에서 번역에 쓸 만한 것(글을 만들 수 있는 Flash 계열, 시험판·이미지·음성 제외)만 골라 새것부터 늘어놓는다.
    static func usableModels(_ data: Data) -> [String] {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = o["models"] as? [[String: Any]] else { return [] }
        let skip = ["preview", "exp", "image", "tts", "audio", "live", "thinking", "embedding", "vision"]
        let names = models.compactMap { m -> String? in
            guard let methods = m["supportedGenerationMethods"] as? [String], methods.contains("generateContent"),
                  let n = (m["name"] as? String)?.replacingOccurrences(of: "models/", with: ""),
                  n.contains("flash"), !skip.contains(where: { n.contains($0) }) else { return nil }
            return n
        }
        return Array(Set(names)).sorted { a, b in
            // 숫자가 큰(새) 모델이 먼저, 같은 세대면 lite 가 아닌 쪽이 먼저
            let va = version(a), vb = version(b)
            if va != vb { return va > vb }
            if a.contains("lite") != b.contains("lite") { return !a.contains("lite") }
            return a < b
        }
    }

    static func version(_ name: String) -> Double {
        let parts = name.split(separator: "-")
        return parts.lazy.compactMap { Double($0) }.first ?? 0
    }

    /// 실패했을 때 사용자에게 보일 말.
    static func errorMessage(status: Int, data: Data) -> String {
        let detail = ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? [String: Any])?["message"] as? String ?? ""
        switch status {
        case 400 where detail.lowercased().contains("api key"), 401, 403:
            return T("Gemini 키가 맞지 않아요. 설정에서 키를 다시 넣어 주세요.", "The Gemini key isn't valid. Enter it again in Settings.")
        case 404:
            return T("이 Gemini 모델을 쓸 수 없어요. 설정에서 다른 모델을 골라 주세요.", "This Gemini model isn't available. Pick another one in Settings.")
        case 429:
            return T("Gemini 무료 사용량을 다 썼어요. 잠시 뒤에 다시 하거나 애플 번역으로 보세요.", "You've used up the free Gemini quota for now. Try again later or use Apple Translation.")
        case 500...599:
            return T("Gemini 서버가 잠시 응답하지 않아요. 조금 뒤에 다시 해 보세요.", "Gemini isn't responding right now. Try again in a moment.")
        default:
            return T("Gemini 번역에 실패했어요", "Gemini translation failed") + (detail.isEmpty ? "" : " (\(detail))")
        }
    }
}
