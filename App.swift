// Dranslate 의 화면. 메뉴 막대 항목, 고른 글 옆의 번역 버튼, 번역 창, 설정 창, 오른쪽 클릭 메뉴(서비스).
import AppKit
import SwiftUI
import Translation
import ServiceManagement

// MARK: - 앱 시작

#if !SNAPSHOT
@main enum Main {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
#endif

enum Brand {
    static let orange = Color(red: 0.761, green: 0.337, blue: 0.047)
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private let watcher = DragWatcher()
    private let hotKey = HotKey()
    private var bubble: BubbleController!
    private var translation: TranslationController!
    private var settingsWindow: NSWindow?
    private let services = ServiceProvider()
    private var pending: Grab?
    private var trustTimer: Timer?
    private var registered: Shortcut?
    private var registeredOn: Bool?
    /// 단축키를 다른 앱이 이미 쓰고 있으면 true. 설정 창에서 알려 준다.
    static var shortcutTaken = false

    func applicationDidFinishLaunching(_ n: Notification) {
        Updates.start()
        NSApp.mainMenu = AppDelegate.editMenu()
        // 모델 목록이 없거나 오래됐으면 조용히 다시 받는다. 목록이 없으면 '자동'이 가장 빠른 모델을 고를 수 없다.
        if Prefs.modelsStale, GeminiClient.key != nil {
            Task { do { try await GeminiClient.refreshModels() } catch { GeminiClient.log("models: refresh failed: \(error.localizedDescription)") } }
        }
        translation = TranslationController()
        bubble = BubbleController()
        bubble.onClick = { [weak self] in
            guard let self, let g = self.pending else { return }
            self.bubble.hide()
            self.translation.show(g)
        }

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let img = NSImage(systemSymbolName: "character.bubble", accessibilityDescription: appName)
        img?.isTemplate = true
        item.button?.image = img
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu

        watcher.onSelection = { [weak self] g, at in self?.selected(g, at: at) }
        watcher.onOtherInput = { [weak self] in self?.bubble.hide() }
        watcher.start()

        HotKey.action = { [weak self] in self?.translateNow() }
        applyShortcut()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.applyShortcut()
        }

        NSApp.servicesProvider = services
        services.handle = { [weak self] text in self?.translateFromService(text) }
        NSUpdateDynamicServices()

        // 개발할 때: -try "글" 로 화면 가운데 글을 번역해 본다
        let args = CommandLine.arguments
        if !SelectionReader.trusted && !args.contains("-try") {
            SelectionReader.askTrust()
            openSettings()
        }
        if let i = args.firstIndex(of: "-try"), i + 1 < args.count, let s = NSScreen.main?.visibleFrame {
            let rect = CGRect(x: s.midX - 150, y: s.midY, width: 300, height: 40)
            translation.show(Grab(text: args[i + 1], rect: rect))
        }
    }

    /// 메뉴 막대가 보이지 않는 앱이라도, ⌘C·⌘V·⌘A 같은 단축키는 메인 메뉴의 '편집' 항목이 받아 처리한다.
    /// 이 메뉴가 없으면 설정 창 입력 칸에 ⌘V 로 붙여 넣을 수 없다.
    static func editMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: T("\(appName) 종료", "Quit \(appName)"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appMenu.addItem(NSMenuItem(title: T("창 닫기", "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: T("편집", "Edit"))
        edit.addItem(NSMenuItem(title: T("실행 취소", "Undo"), action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: T("실행 복귀", "Redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: T("오려 두기", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: T("복사하기", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: T("붙여 넣기", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: T("모두 선택", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = edit
        main.addItem(editItem)
        return main
    }

    // 메뉴는 열 때마다 새로 만든다(권한, 단축키가 바뀌었을 수 있다)
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let go = NSMenuItem(title: T("고른 글 번역하기", "Translate Selection"), action: #selector(menuTranslate), keyEquivalent: "")
        go.target = self
        if Prefs.shortcutOn { go.title += "   " + Prefs.shortcut.display }
        menu.addItem(go)
        if !SelectionReader.trusted {
            let t = NSMenuItem(title: T("⚠︎ 손쉬운 사용 허용하기…", "⚠︎ Allow Accessibility…"), action: #selector(openTrust), keyEquivalent: "")
            t.target = self
            menu.addItem(t)
        }
        menu.addItem(.separator())
        let s = NSMenuItem(title: T("설정…", "Settings…"), action: #selector(openSettingsMenu), keyEquivalent: ",")
        s.target = self
        menu.addItem(s)
        menu.addItem(Updates.menuItem())
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: T("\(appName) 종료", "Quit \(appName)"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func applyShortcut() {
        let s = Prefs.shortcut, on = Prefs.shortcutOn
        guard s != registered || on != registeredOn else { return }
        registered = s
        registeredOn = on
        if on { AppDelegate.shortcutTaken = !hotKey.register(s) } else { hotKey.unregister(); AppDelegate.shortcutTaken = false }
    }

    private func selected(_ g: Grab, at: CGPoint) {
        switch Prefs.dragMode {
        case .button:
            pending = g
            bubble.show(near: at)
        case .instant:
            translation.show(g)
        case .off:
            break
        }
    }

    @objc private func menuTranslate() { translateNow() }

    /// 단축키나 메뉴로 부를 때. 고른 글을 읽고, 읽을 수 없으면 ⌘C 로 복사해서 읽는다.
    func translateNow() {
        bubble.hide()
        let mouse = NSEvent.mouseLocation
        let near = CGRect(x: mouse.x - 1, y: mouse.y - 10, width: 2, height: 20)
        if !SelectionReader.trusted {
            translation.showMessage(T("먼저 시스템 설정에서 \(appName)의 '손쉬운 사용'을 허용해 주세요.",
                                      "First allow \(appName) in System Settings → Privacy & Security → Accessibility."), near: near)
            SelectionReader.askTrust()
            return
        }
        if let s = SelectionReader.selected() {
            translation.show(Grab(text: s.text, rect: s.rect ?? near, point: mouse))
            return
        }
        Task { @MainActor in
            if let text = await SelectionReader.copySelection() {
                translation.show(Grab(text: text, rect: near, point: mouse))
            } else {
                translation.showMessage(T("번역할 글을 먼저 드래그해서 골라 주세요.", "Select some text first, then try again."), near: near)
            }
        }
    }

    private func translateFromService(_ text: String) {
        let mouse = NSEvent.mouseLocation
        let rect = SelectionReader.selected()?.rect ?? CGRect(x: mouse.x - 1, y: mouse.y - 10, width: 2, height: 20)
        translation.show(Grab(text: text, rect: rect, point: mouse))
    }

    @objc private func openTrust() {
        SelectionReader.askTrust()
        SelectionReader.openAccessibilitySettings()
    }

    @objc private func openSettingsMenu() { openSettings() }

    func openSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsRoot()))
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            settingsWindow = w
        }
        settingsWindow?.title = T("\(appName) 설정", "\(appName) Settings")
        settingsWindow?.center()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - 오른쪽 클릭 메뉴 (macOS 서비스)

final class ServiceProvider: NSObject {
    var handle: ((String) -> Void)?

    /// Info.plist 의 NSServices 가 이 이름(translateService)을 부른다.
    @objc func translateService(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let s = pboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return }
        DispatchQueue.main.async { self.handle?(s) }
    }
}

// MARK: - 떠 있는 창

/// 다른 앱을 앞으로 가져오지 않고 맨 위에 뜨는 창. 눌러서 글을 고르거나 복사할 수 있다.
final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { if onEscape?() != true { orderOut(nil) } }  // Esc 로 닫기
    /// Esc 를 창보다 먼저 받는다. true 를 돌려주면 창을 닫지 않는다(답장 칸만 접을 때).
    var onEscape: (() -> Bool)?

    /// 번역문(글 상자)에 포커스가 있으면 Esc 가 자동 완성으로 먹히므로, 창이 먼저 받아서 닫는다.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            // 한글·일본어를 조합하는 중이면 Esc 는 입력기 몫
            if let tv = firstResponder as? NSTextView, tv.hasMarkedText() { super.sendEvent(event); return }
            if onEscape?() == true { return }
            orderOut(nil)
            if Job.logging { print("CLOSED[esc]"); fflush(stdout) }
            return
        }
        super.sendEvent(event)
    }

    /// 맨 위에 띄우고 키보드 포커스도 가져온다. 다른 앱은 앞에 둔 채로(창만 키보드를 받는다).
    func present() {
        orderFrontRegardless()
        makeKey()
        if Job.logging { print("KEY[\(isKeyWindow)]"); fflush(stdout) }
    }

    init(size: CGSize) {
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        hasShadow = true
        backgroundColor = .clear
        isOpaque = false
    }

    /// 둥근 반투명 바탕 위에 SwiftUI 화면을 얹는다.
    func setContent<V: View>(_ view: V, radius: CGFloat) {
        let fx = NSVisualEffectView()
        fx.material = .popover
        fx.state = .active
        fx.blendingMode = .behindWindow
        fx.wantsLayer = true
        fx.layer?.cornerRadius = radius
        fx.layer?.masksToBounds = true
        let host = NSHostingView(rootView: view)
        // 창 크기는 앱이 정한다. SwiftUI 가 잰 최소 크기로 창을 키우지 않게(줄 바꿈 글을 좁게 재면 터무니없이 커진다).
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: fx.leadingAnchor), host.trailingAnchor.constraint(equalTo: fx.trailingAnchor),
            host.topAnchor.constraint(equalTo: fx.topAnchor), host.bottomAnchor.constraint(equalTo: fx.bottomAnchor),
        ])
        contentView = fx
    }
}

// MARK: - 번역 버튼 (고른 글 옆의 작은 단추)

@MainActor
final class BubbleController {
    var onClick: (() -> Void)?
    private let panel = FloatingPanel(size: CGSize(width: 32, height: 32))
    private var timer: Timer?

    init() {
        panel.isMovableByWindowBackground = false
        panel.setContent(BubbleView(action: { [weak self] in self?.onClick?() }), radius: 9)
    }

    func show(near p: CGPoint) {
        let s = panel.frame.size
        var o = CGPoint(x: p.x + 10, y: p.y - s.height - 10)
        if let vf = (NSScreen.screens.first { $0.frame.contains(p) } ?? NSScreen.main)?.visibleFrame {
            o.x = min(max(o.x, vf.minX), vf.maxX - s.width)
            o.y = min(max(o.y, vf.minY), vf.maxY - s.height)
        }
        panel.setFrameOrigin(o)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in self?.hide() }
    }

    func hide() {
        timer?.invalidate()
        panel.orderOut(nil)
    }
}

struct BubbleView: View {
    let action: () -> Void
    var body: some View {
        FirstClickButton(action: action)
            .frame(width: 32, height: 32)
            .help(T("번역하기", "Translate"))
    }
}

/// 다른 앱이 앞에 있어도 한 번에 눌리는 단추.
struct FirstClickButton: NSViewRepresentable {
    let action: () -> Void
    final class Button: NSButton {
        var run: (() -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { run?() }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    }
    func makeNSView(context: Context) -> Button {
        let b = Button()
        b.isBordered = false
        b.imageScaling = .scaleProportionallyUpOrDown
        let img = NSApp.applicationIconImage.copy() as? NSImage
        img?.size = NSSize(width: 30, height: 30)
        b.image = img
        b.run = action
        return b
    }
    func updateNSView(_ v: Button, context: Context) { v.run = action }
}

// MARK: - 번역 창

@MainActor
final class Job: ObservableObject {
    @Published var source = ""
    @Published var sourceLang: String?
    @Published var target = "en"
    @Published var result = ""
    @Published var error: String?
    @Published var busy = false
    @Published var engine: Engine = .apple
    @Published var appleConfig: TranslationSession.Configuration?
    @Published var selection = ""
    @Published var copied: String?
    /// 애플 번역 언어 파일이 없어서 실패했을 때 true.
    @Published var needsLanguageFiles = false
    /// 내 언어(Mac 언어). 받은 글이 이 언어면 내가 쓴 글을 옮기는 중이므로 답장 쓰기를 숨긴다.
    /// '번역할 언어'는 번역 창에서 한 번 바꿔도 저장되므로 내 언어로 보지 않는다.
    @Published var mine = "ko"
    /// Gemini 키가 있는지. 화면을 그릴 때마다 키체인을 읽지 않도록 번역을 시작할 때 한 번 본다.
    @Published var hasGemini = false

    // 답장 쓰기. 받은 메시지(source)의 언어(sourceLang)와 말투로 옮겨 복사한다.
    @Published var replying = false
    @Published var replyText = ""
    @Published var replyResult = ""
    @Published var replyError: String?
    @Published var replyBusy = false
    /// 늘면 답장 칸에 포커스를 둔다.
    @Published var replyFocus = 0
    /// 답장 칸 글의 너비. 창 크기를 정할 때 같은 너비로 높이를 잰다.
    @Published var replyWidth: CGFloat = 320
    private var replySerial = 0
    private var replyTask: Task<Void, Never>?
    private var lastSent = ""
    private var lastSentAt = Date.distantPast

    var resized: (() -> Void)?
    private var serial = 0
    private var geminiTask: Task<Void, Never>?

    func start(_ text: String) {
        source = text
        sourceLang = detectLanguage(text)
        engine = Prefs.engine
        mine = Languages.macDefault(Locale.preferredLanguages)
        hasGemini = GeminiClient.key != nil
        target = Languages.effectiveTarget(source: sourceLang, target: Prefs.resolvedTarget, mac: mine)
        resetReply()
        run()
    }

    func message(_ text: String) {
        serial += 1
        geminiTask?.cancel()
        resetReply()
        source = ""; sourceLang = nil; result = ""; busy = false; selection = ""; needsLanguageFiles = false
        error = text
    }

    func run() {
        serial += 1
        let my = serial
        result = ""; error = nil; busy = true; selection = ""; copied = nil; needsLanguageFiles = false
        geminiTask?.cancel()
        switch engine {
        case .apple:
            Task { await startApple(my) }
        case .gemini:
            let text = source, target = target
            geminiTask = Task {
                do {
                    let r = try await GeminiClient.translate(text, to: target) { [weak self] partial in
                        guard let self, my == self.serial else { return }
                        self.stream(partial)
                    }
                    if my == serial { finish(r) }
                } catch {
                    if my == serial, !Task.isCancelled { fail(error.localizedDescription) }
                }
            }
        }
    }

    private func startApple(_ my: Int) async {
        let src = sourceLang.map { Locale.Language(identifier: $0) }
        let dst = Locale.Language(identifier: target)
        let avail = LanguageAvailability()
        let status: LanguageAvailability.Status
        if let src { status = await avail.status(from: src, to: dst) }
        else { status = (try? await avail.status(for: source, to: dst)) ?? .unsupported }
        guard my == serial else { return }
        if status == .unsupported {
            fail(T("애플 번역은 이 언어를 번역하지 못해요. 설정에서 Gemini를 연결하면 번역할 수 있어요.",
                   "Apple Translation can't translate this language. Connect Gemini in Settings to translate it."))
            return
        }
        if let c = appleConfig, c.source == src, c.target == dst { appleConfig?.invalidate() }
        else { appleConfig = TranslationSession.Configuration(source: src, target: dst) }
    }

    /// 번역 창의 .translationTask 가 부른다.
    func runApple(_ session: TranslationSession) async {
        let my = serial
        guard engine == .apple, busy else { return }
        do {
            let r = try await session.translate(source)
            if my == serial { finish(r.targetText) }
        } catch {
            guard my == serial else { return }
            needsLanguageFiles = true
            fail(T("애플 번역 언어 파일이 아직 없어요. 아래 단추를 눌러 '번역 언어'에서 받은 뒤 다시 해 보세요.",
                   "Apple Translation needs its language files first. Download them under Translation Languages, then try again."))
        }
    }

    /// -try 로 띄웠을 때 결과를 출력한다(개발용).
    static let logging = CommandLine.arguments.contains("-try")

    private var lastResize = Date.distantPast

    /// Gemini 번역문이 들어오는 대로 보여 준다. 창 크기는 너무 자주 바꾸지 않는다.
    private func stream(_ text: String) {
        result = text
        busy = false
        if Date().timeIntervalSince(lastResize) > 0.2 {
            lastResize = Date()
            resized?()
        }
    }

    private func finish(_ text: String) {
        if Job.logging { print("RESULT[\(engine.rawValue) \(sourceLang ?? "?")→\(target)]: \(text)"); fflush(stdout) }
        result = text
        busy = false
        resized?()
    }

    private func fail(_ text: String) {
        if Job.logging { print("ERROR: \(text)"); fflush(stdout) }
        error = text
        busy = false
        resized?()
    }

    func retarget(_ code: String) {
        Prefs.target = code
        target = code
        run()
    }

    func switchEngine(_ e: Engine) {
        engine = e
        run()
    }

    func copy(_ which: String) {
        let s = which == "all" ? result : which == "reply" ? replyResult : selection
        guard !s.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        copied = which
        DispatchQueue.main.asyncAfter(deadline: .now() + (which == "reply" ? 4 : 1.2)) { [weak self] in
            if self?.copied == which { self?.copied = nil }
        }
    }

    // MARK: 답장

    /// 받은 메시지의 언어를 알고, 그 언어가 내 언어와 번역 언어 모두와 다르고, 번역이 끝났고, Gemini 키가 있을 때만 답장을 쓸 수 있다.
    /// 말투를 맞추려면 AI 가 필요해서 답장은 늘 Gemini 로 옮긴다.
    var canReply: Bool {
        guard !source.isEmpty, let l = sourceLang, l != target, l != mine, !busy, error == nil, !result.isEmpty else { return false }
        return hasGemini
    }

    func toggleReply() {
        if replying { closeReply(); return }
        replying = true
        replyFocus += 1
        resized?()
    }

    /// 답장 칸만 접는다. 쓰던 글은 남겨 두어 다시 열면 이어 쓸 수 있다.
    func closeReply() {
        cancelReply()
        replying = false
        resized?()
    }

    /// Esc: 쓰던 답장이 있으면 첫 Esc 는 답장 칸만 접는다. 실수로 날리지 않게.
    func escape() -> Bool {
        guard replying, !replyText.isEmpty else { return false }
        closeReply()
        return true
    }

    /// 새 글을 번역하거나 창을 닫으면 답장은 처음부터.
    private func resetReply() {
        cancelReply()
        replying = false
        replyText = ""; replyResult = ""; replyError = nil; lastSent = ""
        if copied == "reply" { copied = nil }
    }

    private func cancelReply() {
        replySerial += 1
        replyTask?.cancel()
        replyTask = nil
        replyBusy = false
    }

    func sendReply() {
        let text = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard replying, !text.isEmpty, let to = sourceLang else { return }
        // 입력기 때문에 같은 Enter 가 두 번 와도 한 번만
        if text == lastSent, Date().timeIntervalSince(lastSentAt) < 0.8 { return }
        lastSent = text; lastSentAt = Date()

        cancelReply()
        let my = replySerial
        let replyTo = source
        replyResult = ""; replyError = nil; replyBusy = true
        if copied == "reply" { copied = nil }
        resized?()
        replyTask = Task {
            do {
                // 받은 메시지를 함께 보내 그 말투(격식, 반말·존댓말)에 맞춘다
                let r = try await GeminiClient.translate(text, to: to, replyTo: replyTo) { [weak self] partial in
                    guard let self, my == self.replySerial else { return }
                    self.replyResult = partial
                    if Date().timeIntervalSince(self.lastResize) > 0.2 { self.lastResize = Date(); self.resized?() }
                }
                guard my == replySerial else { return }
                replyResult = r.trimmingCharacters(in: .whitespacesAndNewlines)
                replyBusy = false
                if Job.logging { print("REPLY[\(to)]: \(replyResult)"); fflush(stdout) }
                // 채팅 창에 바로 붙여 넣을 수 있게 복사해 둔다(붙여 넣기는 사용자가 한다)
                copy("reply")
                resized?()
            } catch {
                guard my == replySerial, !Task.isCancelled else { return }
                replyError = error.localizedDescription
                replyBusy = false
                resized?()
            }
        }
    }
}

@MainActor
final class TranslationController {
    let job = Job()
    private let panel = FloatingPanel(size: CGSize(width: 380, height: 200))
    private var anchor = CGRect.zero
    private var pointer: CGPoint?
    static let bodyFont = NSFont.systemFont(ofSize: 14)
    static let padding: CGFloat = 16
    /// 글 바깥 부분의 높이: 위 막대 44, 선 1, 글 위아래 여백 24, 아래 줄 30
    static let chrome: CGFloat = 99

    init() {
        panel.setContent(TranslationView(job: job, close: { [weak self] in self?.panel.orderOut(nil) }), radius: 12)
        job.resized = { [weak self] in self?.layout() }
        panel.onEscape = { [weak self] in self?.job.escape() ?? false }
    }

    func show(_ g: Grab) {
        anchor = g.rect
        pointer = g.point
        job.start(g.text)
        layout()
        panel.present()
    }

    func showMessage(_ text: String, near: CGRect) {
        anchor = near
        pointer = nil
        job.message(text)
        layout()
        panel.present()
    }

    private func layout() {
        let text = job.result.isEmpty ? (job.error ?? job.source) : job.result
        let point = pointer ?? CGPoint(x: anchor.midX, y: anchor.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main else { return }
        let vf = screen.visibleFrame
        let size = Placement.size(textWidth: Self.width(text), textHeight: { Self.height(text, width: $0) },
                                  chrome: Self.chrome + (job.error != nil ? 34 : 0), padding: Self.padding, screen: vf)
        guard job.replying, panel.isVisible else {
            let o = Placement.origin(size: size, beside: anchor, pointer: pointer, screen: vf)
            panel.setFrame(CGRect(origin: o, size: size), display: true)
            return
        }
        // 답장 칸 높이만큼 키운다. 답장 칸이 있으면 화면의 60% 까지 쓴다. 넘치면 위의 번역문이 스크롤된다.
        let max = Swift.max(Placement.maxSize(screen: vf).height, (vf.height * 0.6).rounded())
        let w = size.width - Self.padding * 2
        if job.replyWidth != w { job.replyWidth = w }
        let h = Swift.min(size.height + replyHeight(width: w), max)
        // 이미 떠 있는 창은 그 자리에 둔다(사용자가 옮겼을 수 있다). 아래가 화면을 넘으면 위로 올린다.
        let top = Swift.min(panel.frame.maxY, vf.maxY)
        let y = Swift.max(vf.minY, top - h)
        panel.setFrame(CGRect(x: panel.frame.minX, y: y, width: size.width, height: Swift.min(h, top - vf.minY)), display: true)
    }

    /// 답장 칸(ReplyPanel)의 높이. TranslationView.reply 와 맞춘다.
    private func replyHeight(width: CGFloat) -> CGFloat {
        let small = NSFont.systemFont(ofSize: 12)
        func lines(_ s: String, _ font: NSFont, _ w: CGFloat) -> CGFloat {
            NSAttributedString(string: s.isEmpty ? " " : s, attributes: [.font: font])
                .boundingRect(with: CGSize(width: w, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height
        }
        var h: CGFloat = 1 + 10 + 10                                               // 선과 위 여백, 아래 여백
        h += lines(TranslationView.replyHint(job), small, width) + 6               // 안내
        h += Swift.min(Swift.max(Self.height(job.replyText, width: width - 10), 18), 100) + 10  // 입력 칸
        h += 8 + 22                                                                // 단추 줄
        if let e = job.replyError { h += 8 + lines(e, small, width) }
        if !job.replyResult.isEmpty { h += 8 + Swift.min(Self.height(job.replyResult, width: width), 140) }
        return h.rounded(.up)
    }

    static var attributes: [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 3
        return [.font: bodyFont, .paragraphStyle: p]
    }

    /// 한 줄로 늘어놓았을 때 가장 긴 줄의 너비.
    static func width(_ s: String) -> CGFloat {
        s.split(separator: "\n").map { NSAttributedString(string: String($0), attributes: attributes).size().width }.max() ?? 0
    }

    static func height(_ s: String, width: CGFloat) -> CGFloat {
        let storage = NSTextStorage(string: s.isEmpty ? " " : s, attributes: attributes)
        let lm = NSLayoutManager()
        let tc = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        tc.lineFragmentPadding = 0
        lm.addTextContainer(tc)
        storage.addLayoutManager(lm)
        lm.ensureLayout(for: tc)
        return lm.usedRect(for: tc).height + 2
    }
}

struct TranslationView: View {
    @ObservedObject var job: Job
    let close: () -> Void
    @AppStorage(Lang.key) private var language = Lang.auto.rawValue

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .padding(.horizontal, TranslationController.padding)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if job.replying {
                reply
                    .padding(.horizontal, TranslationController.padding)
                    .padding(.bottom, 10)
                    .fixedSize(horizontal: false, vertical: true)
            }
            footer
        }
        .id(language)
        .translationTask(job.appleConfig) { session in await job.runApple(session) }
    }

    private var ui: String { Lang.korean ? "ko" : "en" }

    // 위 막대: 언어, 복사 단추, 닫기. 글이 길어 스크롤해도 늘 보인다.
    private var header: some View {
        HStack(spacing: 6) {
            if job.error == nil || !job.source.isEmpty {
                Text(job.sourceLang.map { Languages.name($0, ui: ui) } ?? T("자동 감지", "Detected"))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                Picker("", selection: Binding(get: { job.target }, set: { job.retarget($0) })) {
                    ForEach(Languages.codes, id: \.self) { Text(Languages.name($0, ui: ui)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .controlSize(.small)
            }
            Spacer(minLength: 4)
            Button { job.copy("all") } label: {
                Label(job.copied == "all" ? T("복사됨", "Copied") : T("전체 복사", "Copy All"),
                      systemImage: job.copied == "all" ? "checkmark" : "doc.on.doc")
            }
            .disabled(job.result.isEmpty)
            .help(T("번역문 전체를 클립보드에 복사", "Copy the whole translation"))
            Button { job.copy("sel") } label: {
                Text(job.copied == "sel" ? T("복사됨", "Copied") : T("선택 복사", "Copy Selected"))
            }
            .disabled(job.selection.isEmpty)
            .help(T("번역문에서 고른 부분만 복사", "Copy only the part you selected"))
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.leading, 2)
                .help(T("닫기 (Esc)", "Close (Esc)"))
        }
        .controlSize(.small)
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .frame(height: 44)
    }

    @ViewBuilder private var content: some View {
        if job.busy {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(T("번역 중…", "Translating…")).foregroundStyle(.secondary)
            }
        } else if let e = job.error {
            VStack(alignment: .leading, spacing: 10) {
                Text(e).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                if job.needsLanguageFiles {
                    Button(T("번역 언어 받으러 가기", "Open Translation Languages")) {
                        if let u = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") { NSWorkspace.shared.open(u) }
                    }.controlSize(.small)
                }
            }
        } else {
            SelectableText(text: job.result, selection: $job.selection)
        }
    }

    // 아래 줄: 어떤 번역을 썼는지, 다른 번역으로 다시 보기
    private var footer: some View {
        HStack(spacing: 8) {
            // 번역 중이거나 끝났으면 실제로 쓴 모델(늦어서 바꿨을 수 있다)
            Text(job.engine == .apple ? T("애플 번역", "Apple Translation") : "Gemini · \(GeminiClient.lastModel ?? GeminiClient.model)")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            if job.replying || job.canReply {
                Button(job.replying ? T("답장 닫기", "Close reply") : T("답장 쓰기", "Reply")) { job.toggleReply() }
                    .help(T("답장을 쓰면 받은 메시지의 언어와 말투로 옮겨요", "Write a reply and get it in the sender's language and tone"))
            }
            if !job.source.isEmpty && !job.busy {
                if job.engine == .gemini {
                    Button(T("애플 번역으로 보기", "Try Apple Translation")) { job.switchEngine(.apple) }
                } else if job.hasGemini {
                    Button(T("Gemini로 보기", "Try Gemini")) { job.switchEngine(.gemini) }
                }
            }
        }
        .buttonStyle(.link)
        .font(.system(size: 11))
        .padding(.horizontal, 12)
        .frame(height: 30)
    }
}

extension TranslationView {
    static func replyHint(_ job: Job) -> String {
        let to = job.sourceLang.map { Languages.name($0, ui: Lang.korean ? "ko" : "en") } ?? ""
        return T("답장을 쓰고 Return을 누르면 \(to)로 옮겨 복사해요 (줄 바꿈은 Shift+Return)",
                 "Write a reply and press Return to translate it into \(to) and copy it (Shift+Return for a new line)")
    }

    // 답장 쓰기: 내가 쓴 답장을 받은 메시지의 언어로 옮긴다.
    @ViewBuilder var reply: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().padding(.bottom, 10)
            Text(Self.replyHint(job))
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 6)
            ReplyField(text: $job.replyText, focus: job.replyFocus, onSend: { job.sendReply() })
                .frame(height: min(max(TranslationController.height(job.replyText, width: job.replyWidth - 10), 18), 100) + 10)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor).opacity(0.6)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            HStack(spacing: 10) {
                Button(T("옮기기", "Translate")) { job.sendReply() }
                    .disabled(job.replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || job.replyBusy)
                if job.replyBusy && job.replyResult.isEmpty {
                    ProgressView().controlSize(.mini)
                    Text(T("옮기는 중…", "Translating…")).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                if !job.replyResult.isEmpty && !job.replyBusy {
                    Button { job.copy("reply") } label: {
                        Text(job.copied == "reply" ? T("복사됨 · 채팅 창에 ⌘V", "Copied · ⌘V in your chat") : T("다시 복사", "Copy again"))
                    }
                }
            }
            .controlSize(.small)
            .frame(height: 22)
            .padding(.top, 8)
            if let e = job.replyError {
                Text(e).font(.system(size: 12)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            if !job.replyResult.isEmpty {
                SelectableText(text: job.replyResult, selection: .constant(""))
                    .frame(height: min(TranslationController.height(job.replyResult, width: job.replyWidth), 140))
                    .padding(.top, 8)
            }
        }
    }
}

/// 답장 입력 칸. Return 은 옮기기, Shift+Return(또는 Option+Return)은 줄 바꿈.
struct ReplyField: NSViewRepresentable {
    @Binding var text: String
    let focus: Int
    let onSend: () -> Void

    func makeCoordinator() -> Coord { Coord(self) }

    final class Coord: NSObject, NSTextViewDelegate {
        var parent: ReplyField
        var focused = 0
        init(_ p: ReplyField) { parent = p }
        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            parent.text = tv.string
        }
        func textView(_ tv: NSTextView, doCommandBy sel: Selector) -> Bool {
            guard sel == #selector(NSResponder.insertNewline(_:)) else { return false }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                tv.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            // 입력기가 마지막 글자를 넣은 다음에 옮긴다
            let send = parent.onSend
            DispatchQueue.main.async { send() }
            return true
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let sv = NSTextView.scrollableTextView()
        sv.drawsBackground = false
        sv.hasVerticalScroller = true
        sv.autohidesScrollers = true
        let tv = sv.documentView as! NSTextView
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.font = TranslationController.bodyFont
        tv.textContainerInset = NSSize(width: 4, height: 5)
        tv.textContainer?.lineFragmentPadding = 0
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.delegate = context.coordinator
        tv.string = text
        return sv
    }

    func updateNSView(_ sv: NSScrollView, context: Context) {
        context.coordinator.parent = self
        let tv = sv.documentView as! NSTextView
        if tv.string != text, !tv.hasMarkedText() { tv.string = text }
        if context.coordinator.focused != focus {
            context.coordinator.focused = focus
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
    }
}

/// 고를 수 있는 글. 고른 부분을 알려 준다.
struct SelectableText: NSViewRepresentable {
    let text: String
    @Binding var selection: String

    func makeCoordinator() -> Coord { Coord(self) }

    final class Coord: NSObject, NSTextViewDelegate {
        var parent: SelectableText
        init(_ p: SelectableText) { parent = p }
        func textViewDidChangeSelection(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            let r = tv.selectedRange()
            let s = r.length > 0 ? (tv.string as NSString).substring(with: r) : ""
            if s != parent.selection { DispatchQueue.main.async { self.parent.selection = s } }
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let sv = NSTextView.scrollableTextView()
        sv.drawsBackground = false
        sv.hasVerticalScroller = true
        sv.autohidesScrollers = true
        let tv = sv.documentView as! NSTextView
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.delegate = context.coordinator
        tv.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attrs))
        return sv
    }

    func updateNSView(_ sv: NSScrollView, context: Context) {
        context.coordinator.parent = self
        let tv = sv.documentView as! NSTextView
        if tv.string != text {
            tv.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attrs))
            tv.scroll(.zero)
        }
    }

    private var attrs: [NSAttributedString.Key: Any] {
        var a = TranslationController.attributes
        a[.foregroundColor] = NSColor.labelColor
        return a
    }
}

// MARK: - 설정 창

struct SettingsRoot: View {
    @AppStorage(Lang.key) private var language = Lang.auto.rawValue
    var body: some View { SettingsView().id(language) }
}

struct SettingsView: View {
    @AppStorage(Lang.key) private var language = Lang.auto.rawValue
    @AppStorage("target") private var target = "auto"
    @AppStorage("engine") private var engine = Engine.apple.rawValue
    @AppStorage("dragMode") private var dragMode = DragMode.button.rawValue
    @AppStorage("geminiModel") private var model = Gemini.auto
    @AppStorage("shortcutOn") private var shortcutOn = true
    @State private var shortcut = Prefs.shortcut
    @State private var recording = false
    @State private var monitor: Any?
    @State private var key = GeminiClient.key ?? ""
    @State private var keyState = ""
    @State private var checking = false
    @State private var models = Prefs.geminiModels
    @State private var modelState = ""
    @State private var trusted = SelectionReader.trusted
    @State private var login = SMAppService.mainApp.status == .enabled
    private let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    private var ui: String { Lang.korean ? "ko" : "en" }

    var body: some View {
        Form {
            Section {
                if trusted {
                    Label(T("손쉬운 사용이 허용되어 있어요", "Accessibility is allowed"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(T("손쉬운 사용 허용이 필요해요", "Accessibility permission needed"), systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(T("다른 앱에서 고른 글을 읽으려면 시스템 설정 → 개인정보 보호 및 보안 → 손쉬운 사용에서 \(appName)을 켜야 해요. 글은 번역할 때만 읽어요.",
                               "To read text you select in other apps, turn on \(appName) in System Settings → Privacy & Security → Accessibility. Text is only read when you translate."))
                            .font(.callout).foregroundStyle(.secondary)
                        Button(T("시스템 설정 열기", "Open System Settings")) {
                            SelectionReader.askTrust()
                            SelectionReader.openAccessibilitySettings()
                        }
                    }
                }
            }

            Section(T("여는 방법", "How to open")) {
                Picker(T("글을 드래그하면", "When you select text"), selection: $dragMode) {
                    ForEach(DragMode.allCases) { Text($0.name).tag($0.rawValue) }
                }
                HStack {
                    Toggle(T("단축키", "Shortcut"), isOn: $shortcutOn)
                    Spacer()
                    Button(recording ? T("키를 누르세요…", "Press keys…") : shortcut.display) { recording ? stopRecording() : startRecording() }
                        .disabled(!shortcutOn)
                        .monospaced()
                    if shortcut != .standard {
                        Button(T("기본값", "Default")) { save(.standard) }.disabled(!shortcutOn)
                    }
                }
                if shortcutOn, let use = shortcut.systemUse {
                    Text(T("macOS의 '\(use)' 단축키와 겹쳐요. 다른 키를 골라 주세요.", "This is macOS's \"\(use)\" shortcut. Pick another one."))
                        .font(.caption).foregroundStyle(.orange)
                } else if shortcutOn && AppDelegate.shortcutTaken {
                    Text(T("다른 앱이 이 단축키를 쓰고 있어요. 다른 키를 골라 주세요.", "Another app uses this shortcut. Pick another one."))
                        .font(.caption).foregroundStyle(.orange)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(T("오른쪽 클릭 메뉴", "Right-click menu"))
                    Text(T("글을 고르고 오른쪽 클릭 → 서비스 → 'Dranslate로 번역하기'", "Select text, right-click → Services → \"Translate with Dranslate\""))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section(T("번역", "Translation")) {
                Picker(T("번역할 언어", "Translate into"), selection: $target) {
                    Text(T("맥 언어 따라가기", "Same as Mac") + " (\(Languages.name(Languages.macDefault(Locale.preferredLanguages), ui: ui)))").tag("auto")
                    Divider()
                    ForEach(Languages.codes, id: \.self) { Text(Languages.name($0, ui: ui)).tag($0) }
                }
                Picker(T("번역 엔진", "Engine"), selection: $engine) {
                    ForEach(Engine.allCases) { Text($0.name).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                if engine == Engine.apple.rawValue {
                    Text(T("맥에 들어 있는 번역이에요. 무료이고, 글이 맥 밖으로 나가지 않아요. 처음 쓰는 언어는 언어 파일을 한 번 받아요.",
                           "Built into your Mac. Free, and your text never leaves the Mac. Each language downloads its files once."))
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    gemini
                }
            }

            Section(T("일반", "General")) {
                Toggle(T("로그인할 때 열기", "Open at login"), isOn: $login)
                    .onChange(of: login) { _, on in
                        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                        catch { login = SMAppService.mainApp.status == .enabled }
                    }
                Picker(T("언어", "Language"), selection: Binding(get: { Lang(rawValue: language) ?? .auto }, set: { Lang.choice = $0; language = $0.rawValue })) {
                    ForEach(Lang.allCases) { Text($0.name).tag($0) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(tick) { _ in trusted = SelectionReader.trusted }
        .onDisappear { stopRecording() }
    }

    @ViewBuilder private var gemini: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(T("왜 Gemini만 연결하나요?", "Why only Gemini?")).font(.callout.bold())
            Text(T("ChatGPT나 Claude 같은 다른 AI는 매달 내는 구독(ChatGPT Plus 등)을 다른 앱에 연결할 수 없어요. 연결하려면 회사마다 'API 키'를 따로 만들고, 구독료와 별도로 쓴 만큼 돈을 내야 해요. Gemini는 구글 계정만 있으면 키를 무료로 만들 수 있고 무료 사용량이 있어서, 돈을 더 내지 않고 AI 번역을 쓸 수 있어요.",
                   "Other AIs like ChatGPT and Claude can't be connected through your monthly subscription (such as ChatGPT Plus). Each one needs a separate \"API key\" that is billed per use, on top of the subscription. Gemini gives you a free key with just a Google account, plus a free quota, so you can use AI translation without paying extra."))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            SecureField(T("Gemini API 키", "Gemini API key"), text: $key)
                .textFieldStyle(.roundedBorder)
            Button(checking ? T("확인 중…", "Checking…") : T("저장", "Save")) { saveKey() }
                .disabled(checking)
        }
        if !keyState.isEmpty { Text(keyState).font(.caption).foregroundStyle(.secondary) }
        Link(T("Gemini 키 무료로 받기 (Google AI Studio) ↗", "Get a free Gemini key (Google AI Studio) ↗"), destination: URL(string: Gemini.keyPage)!)
            .font(.callout)
        HStack {
            Picker(T("모델", "Model"), selection: $model) {
                Text(T("자동: 가장 빠른 모델 (추천)", "Auto: fastest model (recommended)")).tag(Gemini.auto)
                Text(T("늘 최신 Flash-Lite", "Always the newest Flash-Lite") + " (\(Gemini.defaultModel))").tag(Gemini.defaultModel)
                ForEach(models.filter { !$0.contains("latest") }, id: \.self) {
                    Text(Gemini.isPreview($0) ? $0 + T(" (시험판)", " (preview)") : $0).tag($0)
                }
                if model != Gemini.auto, model != Gemini.defaultModel, !models.contains(model) { Text(model).tag(model) }
            }
            Button(T("목록 새로고침", "Refresh list")) { Task { await refreshModels() } }
                .disabled(checking || GeminiClient.key == nil)
        }
        Text(modelState.isEmpty ? modelSummary : modelState)
            .font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .trailing)
        Text(T("Gemini를 쓰면 고른 글이 구글로 보내져요. 무료로 쓰는 동안에는 구글이 그 글을 서비스 개선에 쓸 수 있으니, 비밀이 담긴 글은 애플 번역으로 보세요. 키는 이 맥의 키체인에만 저장돼요.",
               "With Gemini, the text you select is sent to Google. On the free tier Google may use it to improve its services, so use Apple Translation for private text. Your key is stored only in this Mac's Keychain."))
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            // 목록을 아직 못 받았으면 Gemini 설정을 열 때 받아 온다
            .task { if models.isEmpty, GeminiClient.key != nil { await refreshModels() } }
    }

    private var modelSummary: String {
        let auto = Gemini.resolve(choice: Gemini.auto, available: models)
        return models.isEmpty ? T("모델 목록을 아직 받지 못했어요.", "The model list hasn't been loaded yet.")
            : T("모델 \(models.count)개 · 자동이면 \(auto)", "\(models.count) models · Auto uses \(auto)")
    }

    /// 저장된 키로 모델 목록을 다시 받는다.
    @MainActor private func refreshModels() async {
        guard !checking else { return }
        checking = true
        modelState = T("모델 목록을 받는 중…", "Loading the model list…")
        do {
            if let list = try await GeminiClient.refreshModels() { models = list }
            modelState = ""
        } catch {
            modelState = error.localizedDescription
        }
        checking = false
    }

    private func saveKey() {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.isEmpty {
            Keychain.set("gemini", nil)
            keyState = T("키를 지웠어요.", "Key removed.")
            return
        }
        checking = true
        Task { @MainActor in
            do {
                let list = try await GeminiClient.check(key: k)
                Keychain.set("gemini", k)
                Prefs.geminiModels = list
                Prefs.modelsCheckedAt = Date()
                models = list
                modelState = ""
                keyState = T("연결됐어요. 이제 Gemini로 번역해요.", "Connected. Translations now use Gemini.")
            } catch {
                keyState = error.localizedDescription
            }
            checking = false
        }
    }

    private func save(_ s: Shortcut) {
        shortcut = s
        Prefs.shortcut = s
    }

    private func startRecording() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53, e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                stopRecording()  // Esc: 그만두기
                return nil
            }
            if let s = HotKey.shortcut(from: e) {
                save(s)
                stopRecording()
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stopRecording() {
        recording = false
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
    }
}
