// 다른 앱에서 고른 글자와 그 위치를 읽는다. 드래그를 알아채고, 단축키를 받는다.
import AppKit
import ApplicationServices
import Carbon

/// 고른 글과, 화면에서 그 글이 있는 자리(macOS 좌표).
struct Grab {
    let text: String
    let rect: CGRect
    /// 마우스가 있던 곳. 고른 글이 너무 커서 옆에 자리가 없을 때 이 근처에 창을 둔다.
    var point: CGPoint? = nil
}

enum SelectionReader {
    static var trusted: Bool { AXIsProcessTrusted() }

    /// macOS 의 '손쉬운 사용' 허용 창을 띄운다. 허용은 사용자가 직접 한다.
    static func askTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(u)
        }
    }

    private static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    private static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }

    private static func param(_ el: AXUIElement, _ name: String, _ arg: CFTypeRef) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyParameterizedAttributeValue(el, name as CFString, arg, &v) == .success ? v : nil
    }

    /// 지금 글자를 입력하거나 고르고 있는 곳.
    static func focusedElement() -> AXUIElement? {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.4)
        if let v = attr(app, kAXFocusedUIElementAttribute) { return (v as! AXUIElement) }
        // 크롬이나 Electron 앱은 물어볼 때까지 이 기능을 꺼 둔다. 켜 달라고 한 뒤 다시 묻는다.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if let v = attr(app, kAXFocusedUIElementAttribute) { return (v as! AXUIElement) }
        return nil
    }

    /// 고른 글과 자리. 고른 글이 없거나 읽을 수 없으면 nil.
    /// pressedAt 을 주면 그 점이 글 상자 안일 때만 돌려준다(창을 끌어 옮긴 것과 글을 고른 것을 가른다).
    static func selected(pressedAt: CGPoint? = nil) -> (text: String, rect: CGRect?)? {
        guard let el = focusedElement() else { return nil }
        if let p = pressedAt, let frame = frame(of: el), !frame.insetBy(dx: -4, dy: -4).contains(p) { return nil }
        var text = attr(el, kAXSelectedTextAttribute) as? String
        // 웹 페이지(사파리, 크롬)는 글자 표시(text marker)로 물어야 한다
        var marker: CFTypeRef?
        if text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true,
           let m = attr(el, "AXSelectedTextMarkerRange") {
            marker = m
            text = param(el, "AXStringForTextMarkerRange", m) as? String
        }
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return (t, bounds(el, marker: marker))
    }

    /// 고른 글이 화면에서 차지하는 사각형.
    private static func bounds(_ el: AXUIElement, marker: CFTypeRef?) -> CGRect? {
        if let m = marker, let r = rect(param(el, "AXBoundsForTextMarkerRange", m)) { return r }
        if let m = attr(el, "AXSelectedTextMarkerRange"), let r = rect(param(el, "AXBoundsForTextMarkerRange", m)) { return r }
        if let range = attr(el, kAXSelectedTextRangeAttribute),
           let r = rect(param(el, kAXBoundsForRangeParameterizedAttribute, range)) { return r }
        return nil
    }

    private static func frame(of el: AXUIElement) -> CGRect? {
        var p = CGPoint.zero, s = CGSize.zero
        guard let pv = attr(el, kAXPositionAttribute), let sv = attr(el, kAXSizeAttribute),
              AXValueGetValue(pv as! AXValue, .cgPoint, &p), AXValueGetValue(sv as! AXValue, .cgSize, &s),
              s.width > 1, s.height > 1 else { return nil }
        return Placement.flip(CGRect(origin: p, size: s), primaryHeight: primaryHeight)
    }

    private static func rect(_ v: CFTypeRef?) -> CGRect? {
        guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CGRect.zero
        guard AXValueGetValue(v as! AXValue, .cgRect, &r), r.width > 1 || r.height > 1 else { return nil }
        let f = Placement.flip(r, primaryHeight: primaryHeight)
        // 화면 밖을 가리키는 값을 주는 앱도 있다
        guard NSScreen.screens.contains(where: { $0.frame.intersects(f) }) else { return nil }
        return f
    }

    /// 손쉬운 사용으로 읽을 수 없는 앱에서는 ⌘C 를 대신 눌러 복사한 뒤, 클립보드를 원래대로 돌려놓는다.
    static func copySelection() async -> String? {
        // 단축키의 ⌃⌥⇧ 를 아직 누르고 있으면 ⌘C 가 다른 조합이 된다. 뗄 때까지 잠깐 기다린다.
        for _ in 0..<20 {
            let f = CGEventSource.flagsState(.combinedSessionState)
            if f.intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand]).isEmpty { break }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        let pb = NSPasteboard.general
        let saved: [NSPasteboardItem] = (pb.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t) } }
            return copy
        }
        let before = pb.changeCount
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: down)
            e?.flags = .maskCommand
            e?.post(tap: .cghidEventTap)
        }
        for _ in 0..<24 where pb.changeCount == before { try? await Task.sleep(nanoseconds: 25_000_000) }
        guard pb.changeCount != before else { return nil }
        let s = pb.string(forType: .string)
        pb.clearContents()
        if !saved.isEmpty { pb.writeObjects(saved) }
        let t = s?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t?.isEmpty ?? true) ? nil : t
    }
}

// MARK: - 드래그 알아채기

/// 다른 앱에서 마우스로 글을 끌어 고르거나 두 번 눌러 고르면 알려 준다.
final class DragWatcher {
    var onSelection: ((Grab, CGPoint) -> Void)?
    /// 다른 곳을 누르거나 키를 치거나 스크롤하면 부른다(번역 버튼을 치울 때).
    var onOtherInput: (() -> Void)?
    private var monitors: [Any] = []
    private var downAt = CGPoint.zero

    func start() {
        guard monitors.isEmpty else { return }
        let add: (NSEvent.EventTypeMask, @escaping (NSEvent) -> Void) -> Void = { mask, f in
            if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: f) { self.monitors.append(m) }
        }
        add(.leftMouseDown) { [weak self] _ in
            self?.downAt = NSEvent.mouseLocation
            self?.onOtherInput?()
        }
        add(.leftMouseUp) { [weak self] e in self?.mouseUp(e) }
        add([.keyDown, .scrollWheel, .rightMouseDown]) { [weak self] _ in self?.onOtherInput?() }
    }

    private func mouseUp(_ e: NSEvent) {
        let up = NSEvent.mouseLocation, start = downAt
        let dragged = hypot(up.x - start.x, up.y - start.y) > 6
        guard dragged || e.clickCount >= 2 else { return }
        // 앱이 고른 글을 정리할 틈을 조금 준다
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, let s = SelectionReader.selected(pressedAt: start) else { return }
            let fallback = CGRect(x: min(start.x, up.x), y: min(start.y, up.y) - 10,
                                  width: max(abs(up.x - start.x), 2), height: abs(up.y - start.y) + 20)
            // 크롬 등은 가끔 엉뚱하게 큰 사각형을 준다. 마우스를 뗀 곳이 그 안에 없으면 끈 자리로 대신한다.
            let rect = s.rect.flatMap { $0.insetBy(dx: -40, dy: -40).contains(up) ? $0 : nil } ?? fallback
            self.onSelection?(Grab(text: s.text, rect: rect, point: up), up)
        }
    }
}

// MARK: - 단축키

final class HotKey {
    static var action: (() -> Void)?
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?

    /// 다른 앱이 이미 쓰고 있으면 false.
    @discardableResult
    func register(_ s: Shortcut) -> Bool {
        unregister()
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { HotKey.action?() }
                return noErr
            }, 1, &spec, nil, &handler)
        }
        let id = EventHotKeyID(signature: OSType(0x4452_4E53), id: 1)  // 'DRNS'
        return RegisterEventHotKey(s.keyCode, s.mods, id, GetApplicationEventTarget(), 0, &ref) == noErr
    }

    func unregister() {
        if let r = ref { UnregisterEventHotKey(r) }
        ref = nil
    }

    static let keyNames: [Int: String] = {
        let order = "ASDFHGZXCV_BQWERYT123465=97-80]OU[IP_LJ'K;\\,/NM.__`"
        var d: [Int: String] = [:]
        for (i, c) in order.enumerated() where c != "_" { d[i] = String(c) }
        return d
    }()

    /// 키보드 이벤트를 단축키로 바꾼다. 쓸 수 없는 키면 nil.
    static func shortcut(from e: NSEvent) -> Shortcut? {
        var mods: UInt32 = 0
        let f = e.modifierFlags
        if f.contains(.command) { mods |= Shortcut.cmd }
        if f.contains(.shift) { mods |= Shortcut.shift }
        if f.contains(.option) { mods |= Shortcut.option }
        if f.contains(.control) { mods |= Shortcut.control }
        let names: [Int: String] = [kVK_Space: "Space", kVK_Tab: "Tab", kVK_Escape: "Esc", kVK_Return: "↩",
                                    kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
                                    kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"]
        let code = Int(e.keyCode)
        // 한글 입력 상태에서도 같은 이름이 나오도록 글자가 아니라 키 자리로 이름을 정한다
        let key = names[code] ?? HotKey.keyNames[code] ?? ""
        guard !key.isEmpty, !key.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        let s = Shortcut(keyCode: UInt32(code), mods: mods, key: key)
        return s.isUsable ? s : nil
    }
}
