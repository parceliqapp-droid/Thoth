import SwiftUI
import WebKit
import UserNotifications
import AppKit
import ServiceManagement

// MARK: - App

@main
struct ThothApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = ChatStore()
    @StateObject private var login = LoginItem()

    var body: some Scene {
        WindowGroup("Chat") {
            MainView()
                .environmentObject(store)
                .frame(minWidth: 760, minHeight: 480)
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appSettings) {
                Toggle("Open at Login", isOn: Binding(get: { login.enabled }, set: { login.set($0) }))
            }
            CommandGroup(after: .toolbar) {
                Button("Reload") { store.webView.reload() }
                    .keyboardShortcut("r")
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        // `open Thoth.app --args --enable-open-at-login` turns on Open at Login without clicking the menu.
        if CommandLine.arguments.contains("--enable-open-at-login") {
            do { try SMAppService.mainApp.register() } catch { NSLog("Thoth: Open at Login failed: \(error)") }
            NSLog("Thoth: Open at Login status = \(SMAppService.mainApp.status.rawValue)")
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // Show banners even while the app is frontmost but the conversation isn't.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first?.makeKeyAndOrderFront(nil)
        }
        completionHandler()
    }
}

/// "Open at Login" via SMAppService (macOS 13+). Off until the user turns it on from the app menu.
@MainActor
final class LoginItem: ObservableObject {
    @Published private(set) var enabled = SMAppService.mainApp.status == .enabled
    func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change Open at Login"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        enabled = SMAppService.mainApp.status == .enabled
    }
}

// MARK: - Model

struct Conversation: Identifiable, Hashable {
    let id: String          // Google's group id, e.g. "dm/xxxx" or "space/xxxx"
    var name: String
    var unread: Bool
    var isSpace: Bool            // true only for named spaces (Google's "Spaces" list), not group DMs
    var isGroup: Bool { !isSpace && id.hasPrefix("space/") }
}

@MainActor
final class ChatStore: NSObject, ObservableObject {
    @Published var conversations: [Conversation] = []
    @Published var selection: Conversation.ID?
    @Published var pageTitle: String = "Chat"
    @Published var filter = ""   // search text (kept here: @State needs SwiftUI macros missing from Command Line Tools)
    @Published var signInRefused = false
    @Published var currentID: String?          // conversation open in the page, from its URL
    @Published var showGoogleSidebar = false {
        didSet { applyGoogleSidebar() }
    }

    let webView: WKWebView
    private var listFrame: WKFrameInfo?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()          // persistent cookies: stay signed in
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: Scripts.notificationBridge,
                                              injectionTime: .atDocumentStart, forMainFrameOnly: false))
        controller.addUserScript(WKUserScript(source: Scripts.styleAndScrape,
                                              injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        config.userContentController = controller
        // Steve's choice (Dec 16): identify as Safari, since Google Chat refuses WKWebView's default user agent.
        config.applicationNameForUserAgent = "Version/18.2 Safari/605.1.15"
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        let proxy = WeakHandler(self)
        controller.add(proxy, name: "notify")
        controller.add(proxy, name: "conversations")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.load(URLRequest(url: URL(string: "https://chat.google.com/")!))
    }

    var currentName: String? { conversations.first(where: { $0.id == currentID })?.name }

    /// Google's "New chat" lives in its own list, so show that list and press the button there.
    func newChat() {
        showGoogleSidebar = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            let js = """
            const b = [...document.querySelectorAll('button')].find(b => (b.innerText || '').trim() === 'New chat');
            if (b) { b.click(); return true; } return false;
            """
            self?.webView.callAsyncJavaScript(js, arguments: [:], in: self?.listFrame, in: .page) { _ in }
        }
    }

    func open(_ convo: Conversation) {
        guard convo.id != currentID else { return }
        let js = """
        const el = document.querySelector('[data-group-id="\(convo.id)"]');
        if (el) { (el.querySelector('[role="link"],a,div') || el).click(); return true; }
        return false;
        """
        webView.callAsyncJavaScript(js, arguments: [:], in: listFrame, in: .page) { _ in }
    }

    func applyGoogleSidebar() {
        let js = "document.documentElement.classList.toggle('cs-hide-nav', \(!showGoogleSidebar));"
        webView.callAsyncJavaScript(js, arguments: [:], in: listFrame, in: .page) { _ in }
    }

    fileprivate func receive(_ message: WKScriptMessage) {
        switch message.name {
        case "notify":
            guard let body = message.body as? [String: Any] else { return }
            postNotification(title: body["title"] as? String ?? "Chat", body: body["body"] as? String ?? "")
        case "conversations":
            guard let body = message.body as? [String: Any],
                  let items = body["items"] as? [[String: Any]] else { return }
            let list = items.compactMap { d -> Conversation? in
                guard let id = d["id"] as? String, let name = d["name"] as? String, !name.isEmpty else { return nil }
                return Conversation(id: id, name: name, unread: d["unread"] as? Bool ?? false,
                                    isSpace: d["section"] as? String == "space")
            }
            let current = body["current"] as? String
            if current != currentID {
                currentID = current
                if let current, list.contains(where: { $0.id == current }) { selection = current }
            }
            if !list.isEmpty {
                listFrame = message.frameInfo
                if list != conversations { conversations = list }
                let unread = list.filter(\.unread).count
                NSApp.dockTile.badgeLabel = unread > 0 ? "\(unread)" : nil
                if !showGoogleSidebar { applyGoogleSidebar() }
            }
        default: break
        }
    }

    private func postNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    static func isGoogleHost(_ url: URL?) -> Bool {
        guard let host = url?.host?.lowercased() else { return true }
        return host == "google.com" || host.hasSuffix(".google.com") || host.hasSuffix(".gstatic.com")
            || host.hasSuffix(".googleusercontent.com") || host.hasSuffix(".youtube.com")
    }
}

extension ChatStore: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if let url = action.request.url, !Self.isGoogleHost(url), url.scheme?.hasPrefix("http") == true {
            NSWorkspace.shared.open(url)      // ordinary links go to the default browser
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageTitle = webView.title ?? "Chat"
        // Google's refusal page for unsupported browsers lives on accounts.google.com and says so in its text.
        webView.evaluateJavaScript("document.body ? document.body.innerText : ''") { [weak self] result, _ in
            let text = (result as? String ?? "").lowercased()
            Task { @MainActor in
                self?.signInRefused = text.contains("may not be secure") || text.contains("couldn't sign you in")
            }
        }
    }

    // Pop-ups (e.g. sign-in helpers): keep Google ones in this window, send the rest to the browser.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url {
            if Self.isGoogleHost(url) { webView.load(action.request) } else { NSWorkspace.shared.open(url) }
        }
        return nil
    }
}

/// Avoids a retain cycle between WKUserContentController and the store.
final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var store: ChatStore?
    init(_ store: ChatStore) { self.store = store }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { store?.receive(message) }
    }
}

// MARK: - Views

struct MainView: View {
    @EnvironmentObject var store: ChatStore

    var body: some View {
        NavigationSplitView {
            Sidebar(filter: $store.filter)
                .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 360)
        } detail: {
            ZStack(alignment: .top) {
                WebView(webView: store.webView)
                if store.signInRefused {
                    Label("Google refused to sign in from this app. That's the test result we were looking for.",
                          systemImage: "exclamationmark.triangle.fill")
                        .padding(10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding()
                }
            }
            .navigationTitle(store.currentName ?? "Chat")
            .toolbar {
                ToolbarItemGroup {
                    Button { store.newChat() } label: { Label("New chat", systemImage: "square.and.pencil") }
                        .help("Start a new chat")
                    Button { store.webView.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                    Button { store.webView.reload() } label: { Label("Reload", systemImage: "arrow.clockwise") }
                    Toggle(isOn: $store.showGoogleSidebar) {
                        Label("Google's list", systemImage: "list.bullet.rectangle")
                    }
                    .help("Show or hide Google's own conversation list inside the page")
                }
            }
        }
        .searchable(text: $store.filter, placement: .sidebar, prompt: "Find a conversation")
        .onChange(of: store.selection) { _, id in
            if let c = store.conversations.first(where: { $0.id == id }) { store.open(c) }
        }
    }
}

struct Sidebar: View {
    @EnvironmentObject var store: ChatStore
    @Binding var filter: String

    var body: some View {
        List(selection: $store.selection) {
            if store.conversations.isEmpty {
                Text("Sign in on the right. Your conversations will appear here.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            let shown = store.conversations.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
            let dms = shown.filter { !$0.isSpace }
            let spaces = shown.filter(\.isSpace)
            if !dms.isEmpty {
                Section("Direct messages") { ForEach(dms) { ConversationRow(convo: $0) } }
            }
            if !spaces.isEmpty {
                Section("Spaces") { ForEach(spaces) { ConversationRow(convo: $0) } }
            }
        }
        .listStyle(.sidebar)
    }
}

struct ConversationRow: View {
    let convo: Conversation
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: convo.isSpace ? "number" : convo.isGroup ? "person.2.fill" : "person.crop.circle.fill")
                .foregroundStyle(.secondary)
                .frame(width: 22)       // same width for every icon, so the names line up
            Text(convo.name)
                .fontWeight(convo.unread ? .semibold : .regular)
                .lineLimit(1)
            Spacer()
            if convo.unread {
                Circle().fill(Color.accentColor).frame(width: 8, height: 8)
            }
        }
        .tag(convo.id)
    }
}

struct WebView: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

// MARK: - Injected scripts

enum Scripts {
    /// Replaces the web Notification API so Chat's alerts become real Mac notifications.
    static let notificationBridge = """
    (() => {
      const post = (title, opts) => {
        try { window.webkit.messageHandlers.notify.postMessage({ title: String(title || ''), body: String((opts && opts.body) || '') }); } catch (e) {}
      };
      class NativeNotification {
        constructor(title, opts) { post(title, opts); this.title = title; this.body = opts && opts.body; }
        close() {}
        addEventListener() {}
        static get permission() { return 'granted'; }
        static requestPermission(cb) { if (cb) cb('granted'); return Promise.resolve('granted'); }
      }
      NativeNotification.prototype.onclick = null;
      window.Notification = NativeNotification;
      if (navigator.permissions && navigator.permissions.query) {
        const q = navigator.permissions.query.bind(navigator.permissions);
        navigator.permissions.query = (d) => (d && d.name === 'notifications')
          ? Promise.resolve({ state: 'granted', onchange: null }) : q(d);
      }
    })();
    """

    /// Cleans up Google's page to sit inside a Mac window, and reports the conversation list.
    static let styleAndScrape = """
    (() => {
      if (window.__chatShell) return; window.__chatShell = true;
      if (location.hostname !== 'chat.google.com') return;
      const css = `
        html, body { font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif !important; }
        header[role="banner"], [role="banner"] { display: none !important; }
        /* Google sizes the app as "window minus its header"; with the header hidden, fill the window instead. */
        body > div:has(> #dynamite-main-content) { height: 100vh !important; }
        #dynamite-main-content, #dynamite-main-content > div { height: 100% !important; }
        /* Calendar / Keep / Tasks / Contacts strip on the right. */
        [role="complementary"][aria-label="Side panel"] { display: none !important; }
        /* ...the empty column Google keeps for that strip... */
        #dynamite-main-content > div:has([aria-label="Hide side panel"], [aria-label="Show side panel"], [aria-label="Side panel"]):not(:has([data-group-id])) { display: none !important; }
        /* ...and the arrow button that opens and closes that strip. */
        div:has(> [aria-label="Hide side panel"]), div:has(> [aria-label="Show side panel"]),
        [aria-label="Hide side panel"], [aria-label="Show side panel"] { display: none !important; }
        /* Google's own list: kept in place but invisible and behind the page (not removed), because Google only
           renders list items that are on screen, and the native sidebar reads and clicks them. */
        html.cs-hide-nav .cs-nav { position: fixed !important; left: 0 !important; top: 0 !important; height: 100vh !important;
          opacity: 0 !important; pointer-events: none !important; z-index: -1 !important; }
        /* ---- Make Google's message area part of the Mac window ---- */
        :root { --cs-bg: #1e1e1e; --cs-bar: #262626; }
        @media (prefers-color-scheme: light) { :root { --cs-bg: #ffffff; --cs-bar: #f5f5f5; } }
        .cs-flat { border-radius: 0 !important; box-shadow: none !important; }
        .cs-nomargin { margin: 0 !important; }
        .cs-fillw { width: 100% !important; margin-left: 0 !important; margin-right: 0 !important; flex-grow: 1 !important; }
        .cs-fillh { height: 100% !important; margin-top: 0 !important; margin-bottom: 0 !important; }
        .cs-flat.cs-bg { background-color: var(--cs-bg) !important; }
        #dynamite-main-content { background-color: var(--cs-bg) !important; }
        /* System font for text; icon fonts (Material/Symbols, usually <i> or aria-hidden) are left alone. */
        #dynamite-main-content :is(div, span, p, a, button, input, textarea, [role=textbox], [role=heading]):not([aria-hidden=true]):not([class*=material]):not([class*=symbols]):not([class*=icon]) {
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif !important; }
        /* Slimmer composer (the box around the message field carries these data attributes). */
        div[data-is-compact][data-placeholder] { padding: 6px 12px 10px !important; margin: 0 12px !important; background-color: transparent !important; }
        ::-webkit-scrollbar { width: 8px; } ::-webkit-scrollbar-thumb { background: rgba(128,128,128,.35); border-radius: 4px; }
      `;
      const style = document.createElement('style'); style.textContent = css;
      (document.head || document.documentElement).appendChild(style);

      // Words Google puts beside names for screen readers (presence, kind, buttons): never a name.
      const NOISE = /^(away|active|online|offline|busy|idle|do not disturb|out of office|in a meeting|muted|conversation|space|group:?|open in a pop-up|options|press tab for more options\\.?|mark as (un)?read|unread|starred|pinned|new|\\d+)$/i;
      const cleanLines = el => (el.innerText || '').split('\\n').map(s => s.trim().replace(/^[\\s,]+|[\\s,]+$/g, '')).filter(s => s && !NOISE.test(s));

      // The column holding Google's list: the ancestor of the DM list that sits directly in the main content row.
      const markNav = () => {
        const list = document.querySelector('[role=group][aria-label^="List of Direct"]');
        const main = document.getElementById('dynamite-main-content');
        if (!list || !main) return;
        for (let n = list; n && n.parentElement; n = n.parentElement) {
          if (n.parentElement.parentElement === main) { n.classList.add('cs-nav'); return; }
        }
      };

      const currentID = () => {
        const m = location.pathname.match(/\\/(dm|chat|space|room)\\/([^\\/?#]+)/);
        if (!m) return null;
        const el = document.querySelector('[data-group-id$="/' + CSS.escape(m[2]) + '"]');
        return el ? el.getAttribute('data-group-id') : (m[1] === 'dm' ? 'dm/' : 'space/') + m[2];
      };

      // Google draws the conversation as a rounded card with margins; flatten every big container between
      // the conversation ([role=main]) and the app root so it fills the pane edge to edge.
      const flatten = () => {
        const root = document.getElementById('dynamite-main-content');
        if (!root) return;
        const rb = root.getBoundingClientRect(), W = rb.width;
        // Whatever view is showing (a conversation or Home), start from the middle of the pane.
        const main = document.querySelector('[role=main]') || document.elementFromPoint(rb.left + W * 0.6, rb.top + rb.height * 0.5);
        if (!main || !root.contains(main)) return;
        const mark = n => {
          if (n.classList.contains('cs-seen')) return;
          n.classList.add('cs-seen');
          const c = getComputedStyle(n);
          if (parseFloat(c.borderTopLeftRadius) > 0 || parseFloat(c.borderBottomLeftRadius) > 0 || c.boxShadow !== 'none') n.classList.add('cs-flat');
          // Positive side margins make the gutter around the card; negative ones are Google's own layout fixes, so keep those.
          if (parseFloat(c.marginLeft) > 0 || parseFloat(c.marginRight) > 0) n.classList.add('cs-nomargin');
          if (c.backgroundColor !== 'rgba(0, 0, 0, 0)' && n.getBoundingClientRect().width > W * 0.5) n.classList.add('cs-flat', 'cs-bg');
        };
        // A container a few points short of its parent is the card's gutter: stretch it to the parent.
        const fill = n => {
          const p = n.parentElement; if (!p) return;
          const a = n.getBoundingClientRect(), b = p.getBoundingClientRect();
          const dw = b.width - a.width, dh = b.height - a.height;
          if (dw > 0 && dw <= 24) n.classList.add('cs-fillw');
          if (dh > 0 && dh <= 24) n.classList.add('cs-fillh');
        };
        for (let n = main; n && n !== root; n = n.parentElement) { mark(n); if (n.getBoundingClientRect().width > W * 0.8) fill(n); }
        main.querySelectorAll(':scope > *, :scope > * > *').forEach(n => { if (n.getBoundingClientRect().width > W * 0.8) mark(n); });
      };

      let last = '';
      const scrape = () => {
        markNav();
        flatten();
        const seen = new Set(); const out = [];
        document.querySelectorAll('[role=group][aria-label^="List of"] [data-group-id]').forEach(el => {
          const id = el.getAttribute('data-group-id');
          if (!id || seen.has(id) || !/^(dm|space)\\//.test(id)) return;
          const label = (el.closest('[role=group][aria-label]').getAttribute('aria-label') || '').toLowerCase();
          const section = label.includes('direct') ? 'dm' : label.includes('space') ? 'space' : null;
          if (!section) return;
          const dn = el.querySelector('[data-name]');
          const name = (dn && dn.getAttribute('data-name')) || cleanLines(el)[0] || '';
          if (!name) return;
          seen.add(id);
          const bold = [...el.querySelectorAll('span,div')].some(n => parseInt(getComputedStyle(n).fontWeight, 10) >= 600);
          out.push({ id, name, section, unread: bold || /unread/i.test(el.getAttribute('aria-label') || '') });
        });
        const payload = { items: out, current: currentID() };
        const json = JSON.stringify(payload);
        if (out.length && json !== last) {
          last = json;
          try { window.webkit.messageHandlers.conversations.postMessage(payload); } catch (e) {}
        }
      };
      setInterval(scrape, 1500);
      scrape();
    })();
    """
}
