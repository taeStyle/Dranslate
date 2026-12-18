// ./test.sh 로 돌린다. 화면 없이 Core.swift 의 계산을 확인한다.
import Foundation
import CoreGraphics

@main enum Tests {
    nonisolated(unsafe) static var failed = 0
    static func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { failed += 1 } }

    static func main() {
        Lang.forced = .ko

        // 언어
        check(Languages.normalize("en-US") == "en", "en-US 는 영어")
        check(Languages.normalize("ko_KR") == "ko", "ko_KR 는 한국어")
        check(Languages.normalize("zh-Hant-TW") == "zh-Hant", "대만 중국어는 번체")
        check(Languages.normalize("zh-CN") == "zh-Hans", "중국 중국어는 간체")
        check(Languages.normalize("pt-BR") == "pt", "브라질 포르투갈어")
        check(Languages.normalize("sv") == nil, "목록에 없는 언어는 nil")
        check(Languages.macDefault(["sv-SE", "ko-KR", "en"]) == "ko", "맥 언어 목록에서 처음 나오는 지원 언어")
        check(Languages.macDefault(["sv-SE"]) == "en", "지원 언어가 없으면 영어")
        check(Languages.name("en", ui: "ko") == "영어", "한국어 화면에서 영어의 이름")
        check(Languages.englishName("ko") == "Korean", "AI 에게는 Korean")
        check(Languages.effectiveTarget(source: "en", target: "ko", mac: "ko") == "ko", "영어 글은 한국어로")
        check(Languages.effectiveTarget(source: "ko", target: "ko", mac: "ko") == "en", "한국어 글을 한국어로 하려면 영어로")
        check(Languages.effectiveTarget(source: "en", target: "en", mac: "ja") == "ja", "영어 글을 영어로 하려면 맥 언어로")
        check(Languages.effectiveTarget(source: "en", target: "en", mac: "en") == "ko", "맥 언어도 영어면 한국어로")
        check(Languages.effectiveTarget(source: nil, target: "ko", mac: "ko") == "ko", "언어를 모르면 그대로")

        // 창 크기: 화면의 30% 를 넘지 않는다
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let m = Placement.maxSize(screen: screen)
        check(m.width == 454 && m.height == 283, "최대 크기는 화면의 30% (\(m))")
        let small = CGRect(x: 0, y: 0, width: 1024, height: 640)
        check(Placement.maxSize(screen: small).width == 360, "작은 화면에서도 단추가 들어갈 만큼은 둔다")
        let short = Placement.size(textWidth: 80, textHeight: { _ in 20 }, chrome: 99, padding: 16, screen: screen)
        check(short.width == 360 && short.height == 120, "짧은 글은 작은 창 (\(short))")
        let long = Placement.size(textWidth: 5000, textHeight: { _ in 900 }, chrome: 99, padding: 16, screen: screen)
        check(long == m, "긴 글은 최대 크기에서 멈추고 스크롤")

        // 창 위치
        let size = CGSize(width: 400, height: 200)
        func sel(_ x: CGFloat, _ w: CGFloat = 100) -> CGRect { CGRect(x: x, y: 500, width: w, height: 20) }
        let mid = Placement.origin(size: size, beside: sel(700), screen: screen)
        check(mid.x == 810, "가운데 글이면 오른쪽에 (\(mid.x))")
        check(mid.y == 320, "창 윗변을 글 윗변에 맞춘다 (\(mid.y))")
        let left = Placement.origin(size: size, beside: sel(40), screen: screen)
        check(left.x == 150, "왼쪽 글이면 오른쪽에")
        let right = Placement.origin(size: size, beside: sel(1300), screen: screen)
        check(right.x == 1300 - 10 - 400, "오른쪽 글이면 왼쪽에")
        // 오른쪽에 자리가 없으면 왼쪽으로
        let tight = Placement.origin(size: size, beside: sel(720, 400), screen: screen)
        check(tight.x == 720 - 10 - 400, "가운데라도 오른쪽에 자리가 없으면 왼쪽에 (\(tight.x))")
        // 화면을 가로지르는 긴 줄이면 아래에
        let wide = Placement.origin(size: size, beside: sel(20, 1470), screen: screen)
        check(wide.y == 500 - 10 - 200 && wide.x == 20, "양옆에 자리가 없으면 글 아래에 (\(wide))")
        // 화면 맨 위의 글: 위로 나가지 않는다
        let top = Placement.origin(size: size, beside: CGRect(x: 700, y: 930, width: 100, height: 14), screen: screen)
        check(top.y + size.height <= screen.maxY, "화면 위로 나가지 않는다")
        let bottom = Placement.origin(size: size, beside: CGRect(x: 700, y: 10, width: 100, height: 14), screen: screen)
        check(bottom.y >= screen.minY, "화면 아래로 나가지 않는다")
        // 오른쪽에 있는 두 번째 모니터
        let second = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
        let s2 = Placement.origin(size: size, beside: CGRect(x: 1600, y: 500, width: 100, height: 20), screen: second)
        check(s2.x == 1710, "두 번째 모니터 왼쪽의 글은 오른쪽에")
        // 화면을 거의 다 덮는 큰 선택: 화면 구석이 아니라 마우스 옆에
        let huge = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let nearMouse = Placement.origin(size: size, beside: huge, pointer: CGPoint(x: 800, y: 600), screen: screen)
        check(nearMouse == CGPoint(x: 820, y: 380), "큰 선택이면 마우스 오른쪽 아래에 (\(nearMouse))")
        let nearRightEdge = Placement.origin(size: size, beside: huge, pointer: CGPoint(x: 1400, y: 100), screen: screen)
        check(nearRightEdge == CGPoint(x: 980, y: 120), "오른쪽·아래에 자리가 없으면 마우스 왼쪽 위에 (\(nearRightEdge))")
        // 스크롤해서 안 보이는 곳까지 이어진 선택은 보이는 부분만 본다
        let tall = Placement.origin(size: size, beside: CGRect(x: 300, y: -2000, width: 500, height: 2600), screen: screen)
        check(tall.x == 810 && tall.y == 400, "화면 밖으로 이어진 선택은 보이는 부분 옆에 (\(tall))")
        check(Placement.flip(CGRect(x: 10, y: 100, width: 50, height: 20), primaryHeight: 982) == CGRect(x: 10, y: 862, width: 50, height: 20), "왼쪽 위 기준 좌표를 뒤집는다")

        // 단축키
        check(Shortcut.standard.display == "⌃⌘E", "기본 단축키는 ⌃⌘E")
        check(Shortcut.standard.systemUse == nil, "기본 단축키는 macOS 단축키와 겹치지 않는다")
        check(Shortcut(keyCode: 2, mods: Shortcut.control | Shortcut.cmd, key: "D").systemUse == "사전에서 찾아보기", "⌃⌘D 는 사전")
        check(!Shortcut(keyCode: 14, mods: Shortcut.shift, key: "E").isUsable, "⇧ 만으로는 쓸 수 없다")
        let back = try? JSONDecoder().decode(Shortcut.self, from: JSONEncoder().encode(Shortcut.standard))
        check(back == .standard, "단축키 저장과 읽기")

        // Gemini
        let body = String(data: Gemini.body(text: "Hello", target: "ko", thinking: "minimal"), encoding: .utf8) ?? ""
        check(body.contains("Korean") && body.contains("Hello") && body.contains("thinkingLevel") && body.contains("minimal"), "요청에 언어, 글, 생각 줄이기")
        let plain = String(data: Gemini.body(text: "Hello", target: "ko", thinking: nil), encoding: .utf8) ?? ""
        check(!plain.contains("thinking"), "생각 설정을 빼고 보낼 수도 있다")
        check(Gemini.chunk(Data(#"{"candidates":[{"content":{"parts":[{"text":" 안녕"}]}}]}"#.utf8)) == " 안녕", "스트리밍 조각은 빈칸까지 그대로")
        let avail = ["gemini-3.8-flash", "gemini-3.6-flash", "gemini-3.5-flash-lite", "gemini-flash-latest"]
        check(Gemini.resolve(choice: "auto", available: avail) == "gemini-3.5-flash-lite", "자동이면 가장 새 Flash-Lite")
        check(Gemini.resolve(choice: "auto", available: ["gemini-3.8-flash"]) == "gemini-3.8-flash", "Lite 가 없으면 Flash")
        check(Gemini.resolve(choice: "auto", available: []) == "gemini-flash-lite-latest", "목록이 없으면 최신 Flash-Lite 별명")
        check(Gemini.resolve(choice: "auto", available: ["gemini-3.1-flash-lite", "gemini-3.9-flash-lite-preview", "gemini-3.5-flash-lite"]) == "gemini-3.5-flash-lite", "순서와 상관없이 가장 새 안정판 Lite")
        check(Gemini.resolve(choice: "auto", available: ["gemini-3.9-flash-lite-preview", "gemini-3.8-flash"]) == "gemini-3.9-flash-lite-preview", "안정판 Lite 가 없으면 시험판 Lite")
        check(Gemini.resolve(choice: "auto", available: ["gemini-4-flash-preview", "gemini-3.8-flash"]) == "gemini-3.8-flash", "Lite 가 없으면 안정판 Flash")
        check(Gemini.resolve(choice: "auto", available: ["gemini-4-flash-preview"]) == "gemini-flash-lite-latest", "시험판 Flash 만 있으면 별명")
        let fb = ["gemini-3.8-flash", "gemini-3.5-flash-lite", "gemini-3.1-flash-lite", "gemini-3.9-flash-lite-preview"]
        check(Gemini.fallback(current: "gemini-3.5-flash-lite", available: fb) == "gemini-3.1-flash-lite", "늦으면 다른 안정판 Lite 로")
        check(Gemini.fallback(current: "gemini-3.8-flash", available: fb) == "gemini-3.5-flash-lite", "Flash 가 늦으면 Lite 로")
        check(Gemini.fallback(current: "gemini-3.5-flash-lite", available: ["gemini-3.5-flash-lite"]) == "gemini-flash-lite-latest", "다른 Lite 가 없으면 별명")
        check(Gemini.fallback(current: "gemini-flash-lite-latest", available: []) == nil, "바꿀 것이 없으면 nil")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        check(Gemini.modelsStale(count: 0, checkedAt: now, now: now), "목록이 비었으면 다시 받는다")
        check(Gemini.modelsStale(count: 3, checkedAt: nil, now: now), "받은 때를 모르면 다시 받는다")
        check(!Gemini.modelsStale(count: 3, checkedAt: now - 2 * 86400, now: now), "이틀 전 목록은 그대로")
        check(Gemini.modelsStale(count: 3, checkedAt: now - 8 * 86400, now: now), "8일 지난 목록은 다시 받는다")
        let ri = Gemini.replyInstruction(target: "en", replyTo: "Hey, you free tonight?")
        check(ri.contains("English") && ri.contains("tone") && ri.contains("translation only") && ri.hasSuffix("Hey, you free tonight?"), "답장 지시문에 언어, 말투, 받은 메시지")
        func sys(_ d: Data) -> String {
            let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
            return (((o?["systemInstruction"] as? [String: Any])?["parts"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        }
        let rb = Gemini.body(text: "좋아, 8시에 봐", target: "en", thinking: nil, replyTo: "Wanna grab dinner? \"8pm\"")
        check(sys(rb) == Gemini.replyInstruction(target: "en", replyTo: "Wanna grab dinner? \"8pm\"") && String(data: rb, encoding: .utf8)!.contains("좋아, 8시에 봐"), "답장 요청은 답장 지시문으로")
        check(sys(Gemini.body(text: "좋아", target: "en", thinking: nil)) == Gemini.instruction(target: "en"), "보통 번역은 번역 지시문으로")
        check(Gemini.finishReason(Data(#"{"candidates":[{"content":{"parts":[{"text":"."}]},"finishReason":"STOP"}]}"#.utf8)) == "STOP", "끝난 까닭 읽기")
        check(Gemini.finishReason(Data(#"{"promptFeedback":{"blockReason":"SAFETY"}}"#.utf8)) == "BLOCKED:SAFETY", "막힌 까닭 읽기")
        check(Gemini.finishReason(Data(#"{"candidates":[{"content":{"parts":[{"text":"a"}]}}]}"#.utf8)) == nil && Gemini.finishReason(Data("[DONE]".utf8)) == nil, "까닭이 없으면 nil")
        let p1 = Data(#"{"models":[{"name":"models/gemini-3.1-flash-lite","supportedGenerationMethods":["generateContent"]}],"nextPageToken":"abc"}"#.utf8)
        let p2 = Data(#"{"models":[{"name":"models/gemini-3.5-flash-lite","supportedGenerationMethods":["generateContent"]}]}"#.utf8)
        check(Gemini.nextPageToken(p1) == "abc" && Gemini.nextPageToken(p2) == nil && Gemini.nextPageToken(Data("junk".utf8)) == nil, "다음 쪽 표시")
        check(Gemini.usableModels(pages: [p1, p2]) == ["gemini-3.5-flash-lite", "gemini-3.1-flash-lite"], "여러 쪽을 합친다")
        check(Gemini.resolve(choice: "gemini-3.8-flash", available: avail) == "gemini-3.8-flash", "직접 고른 모델은 그대로")
        let reply = #"{"candidates":[{"content":{"parts":[{"text":"생각 중","thought":true},{"text":"안녕하세요\n"}]}}]}"#
        check(Gemini.parse(Data(reply.utf8)) == "안녕하세요", "생각 과정은 빼고 번역문만")
        check(Gemini.parse(Data("{}".utf8)) == nil, "빈 응답은 nil")
        let list = #"""
        {"models":[
         {"name":"models/gemini-2.5-flash","supportedGenerationMethods":["generateContent"]},
         {"name":"models/gemini-3.8-flash","supportedGenerationMethods":["generateContent","countTokens"]},
         {"name":"models/gemini-3.8-flash-lite","supportedGenerationMethods":["generateContent"]},
         {"name":"models/gemini-3-flash-preview","supportedGenerationMethods":["generateContent"]},
         {"name":"models/gemini-3.8-flash-image","supportedGenerationMethods":["generateContent"]},
         {"name":"models/gemini-flash-lite-latest","supportedGenerationMethods":["generateContent"]},
         {"name":"models/gemini-3.8-flash-preview-tts","supportedGenerationMethods":["generateContent"]},
         {"name":"models/gemini-3.5-pro","supportedGenerationMethods":["generateContent"]},
         {"name":"models/text-embedding-004","supportedGenerationMethods":["embedContent"]}]}
        """#
        check(Gemini.usableModels(Data(list.utf8)) == ["gemini-3.8-flash", "gemini-3.8-flash-lite", "gemini-2.5-flash", "gemini-3-flash-preview"], "안정판 새것부터, 시험판은 뒤에. 이미지·음성·별명·Pro 는 뺀다")
        check(Gemini.errorMessage(status: 429, data: Data()).contains("무료 사용량"), "429 는 무료 사용량")
        check(Gemini.errorMessage(status: 403, data: Data()).contains("키"), "403 은 키 문제")

        print(failed == 0 ? "\n모두 통과" : "\n\(failed)개 실패")
        exit(failed == 0 ? 0 : 1)
    }
}
