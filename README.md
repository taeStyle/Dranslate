# Dranslate

**English** | [한국어](README.ko.md)

**Website:** [itchworks.net/en/dranslate](https://itchworks.net/en/dranslate)

A macOS menu bar app that translates the text you select. Drag over any text on your Mac, in a web page, a PDF or a document, and the translation opens in a small window right next to it. The name is *Drag* + *Translate*.

<img src="docs/screen-en.png" width="640" alt="A web page with a Korean sentence selected, and the Dranslate window next to it showing the English translation with Copy All and Copy Selected buttons">

## Why I made it

When I read something in another language, I kept copying a sentence, switching to a translator, pasting it, reading the result and switching back. I wanted the translation to appear where I was already looking, without leaving the page.

## Features

- **Three ways to open it**
  - *Drag:* select text with the mouse (or double-click a word) and a small translate button appears next to it. Click it to translate. In Settings you can make the translation open right away instead, or turn this off.
  - *Shortcut:* press **⌃⌘E** (Control-Command-E). You can change it in Settings. It avoids shortcuts macOS already uses, and warns you if the one you pick is taken.
  - *Right-click:* select text, right-click, and choose **Services → Translate with Dranslate**.
- **Detects the language** of the text, and translates into your Mac's language by default. If the text is already in that language, it translates into English instead.
- **The translation window**
  - Floats above every window, including full-screen apps.
  - Opens next to the text: to the left when the text is on the right side of the screen, and to the right otherwise. It never goes off screen.
  - Stays within 30% of the screen's width and height; longer translations scroll.
  - **Copy All** and **Copy Selected** buttons stay at the top. You can also select part of the translation and press ⌘C.
  - A menu at the top switches the target language. Press Esc to close it.
  - **Reply:** after translating a foreign-language message with Gemini, click "Reply" at the bottom to open a reply box. Write in your language and press Return: the reply is translated into the sender's language and tone and copied to the clipboard, ready to paste with ⌘V. Shift+Return adds a new line, and Esc folds the reply box.
- **Two translation engines**
  - **Apple Translation** (default): built into macOS. It's free, fast and works offline, and your text never leaves your Mac. It supports about 20 languages, including English, Korean, Japanese, Chinese, Spanish, French and German. Each language downloads its files once.
  - **Gemini** (optional): connect your own free Gemini API key for more natural translations. The text appears as it is written. By default it picks the fastest, newest Flash-Lite model. The app refreshes the model list every 7 days, or right away with "Refresh list" in Settings. If the first words don't arrive within 12 seconds or Google is busy (503, 429 and so on), it retries once with another Flash-Lite model.

### Why only Gemini?

Other AI services, such as ChatGPT and Claude, can't be connected through a monthly subscription like ChatGPT Plus. Each one needs a separate API key that is billed per use, on top of the subscription. Gemini gives you a free key with just a Google account, plus a free daily quota, so you can use AI translation without paying extra.

## Language

Dranslate follows your Mac's language: Korean on a Korean Mac, English everywhere else. To pick one yourself, open **Settings** and choose **Language**.

## Install

You need an Apple Silicon Mac with macOS 15 or later. So far it has only been tested on macOS 27.

1. Download the DMG file from [Releases](https://github.com/taeStyle/Dranslate/releases/latest), open it, and drag `Dranslate.app` to the Applications folder. From then on the app tells you when a new version is out and can update itself.
2. Open the app. It isn't signed with an Apple certificate, so macOS may block it. If it does, go to **System Settings → Privacy & Security** and click **Open Anyway**.
3. Allow Dranslate under **System Settings → Privacy & Security → Accessibility**. macOS requires this for an app to read text you select in other apps.
4. A speech bubble icon appears in the menu bar. Select some text and try it.

To use Gemini, get a free key at [Google AI Studio](https://aistudio.google.com/apikey), then open **Settings**, choose **Gemini**, paste the key and click **Save**.

## Privacy

- Dranslate reads the selected text only when you translate it, and keeps no history.
- With Apple Translation, everything happens on your Mac.
- With Gemini, the text you translate is sent to Google. On the free tier Google may use it to improve its services, so use Apple Translation for private text. Your key is stored only in your Mac's Keychain.
- When an app doesn't share its selected text, the shortcut copies the selection with ⌘C and then puts your clipboard back as it was.

## Things to know

- Some apps don't share selected text (for example, text inside images or games). The shortcut and the right-click menu still work in most of them.
- Each update of an unsigned app resets the Accessibility permission. If the drag button stops appearing after an update, turn Dranslate off and on again in Accessibility.

## Build it yourself

You need the Xcode command line tools.

```bash
./build.sh
```

Copy `build/Dranslate.app` to your Applications folder. `./test.sh` runs the tests.

## License

[MIT](LICENSE)

---

Built with [Claude Code](https://claude.com/claude-code).
