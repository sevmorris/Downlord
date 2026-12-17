import Combine
import DernlerdKit
import SwiftUI
import WebKit

/// The Takeout window. It exists so you can sign in to Google yourself, and so links that need a fresh
/// sign-in can pass through it. It never downloads: it stops at the file and hands the address to the queue.
@MainActor
final class Browser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    @Published private(set) var address: URL?
    @Published private(set) var isLoading = false
    @Published private(set) var isSignInPage = false
    @Published var message: String?

    private let queue: DownloadQueue
    private var hosts: HostPolicy { queue.settings.hosts }
    private var clicked: TakeoutLink?
    /// True while the window is following a link for the queue rather than for the person.
    private var isFetchingLink = false
    private var isShowingPage = false
    private var watches: Set<AnyCancellable> = []

    init(queue: DownloadQueue, privately: Bool) {
        self.queue = queue
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = privately ? .nonPersistent() : .default()
        // What Safari appends, as other WebKit browsers do. Without it Google serves its pages for unknown browsers.
        configuration.applicationNameForUserAgent = "Version/\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion).0 Safari/605.1.15"
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.publisher(for: \.url).sink { [weak self] url in
            guard let self else { return }
            address = url
            isSignInPage = hosts.isSignIn(url)
        }.store(in: &watches)
        webView.publisher(for: \.isLoading).sink { [weak self] in self?.isLoading = $0 }.store(in: &watches)
        queue.$signInPart.removeDuplicates().compactMap { $0 }.receive(on: DispatchQueue.main).sink { [weak self] id in
            self?.fetchLink(for: id)
        }.store(in: &watches)
    }

    func goHome() { isFetchingLink = false; isShowingPage = false; webView.load(URLRequest(url: hosts.startPage)) }

    /// If Google still knows you, this goes straight through without showing anything.
    private func fetchLink(for id: String) {
        guard let part = queue.part(id) else { return }
        isFetchingLink = true
        isShowingPage = false
        webView.load(URLRequest(url: part.entryURL))
    }

    /// Lets the link run all the way, so a page Google sends in place of the file can be read.
    func show(_ part: Part) { isFetchingLink = false; isShowingPage = true; webView.load(URLRequest(url: part.entryURL)) }

    func cookies() async -> [HTTPCookie] {
        await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
    }

    func userAgent() async -> String? {
        try? await webView.evaluateJavaScript("navigator.userAgent") as? String
    }

    /// Collects every part's link from the page that is open.
    func grabLinks() async {
        let script = """
        (() => {
          const found = new Set();
          for (const element of document.querySelectorAll('*')) {
            for (const attribute of element.attributes) {
              if (!attribute.value.includes('/download') && !attribute.value.includes('takeout/download')) continue;
              try { found.add(new URL(attribute.value, document.baseURI).href); } catch {}
            }
          }
          return [...found];
        })()
        """
        let addresses = (try? await webView.evaluateJavaScript(script) as? [String]) ?? []
        let links = addresses.compactMap { URL(string: $0) }.compactMap { TakeoutLink($0, hosts: hosts) }
        let unique = Dictionary(links.map { ($0.partID, $0) }, uniquingKeysWith: { first, _ in first })
        if unique.isEmpty {
            message = "No download links on this page. Open your export so its list of parts shows. If the parts are listed and this still finds nothing, click one Download button here, then use Add Parts."
            return
        }
        let added = queue.add(Array(unique.values))
        if added == 0 { message = "All \(unique.count) parts on this page are already in the list." }
    }

    private func take(_ url: URL) {
        isFetchingLink = false
        isShowingPage = false
        queue.capture(url, clicked: clicked)
        clicked = nil
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, action.targetFrame?.isMainFrame != false else { return .allow }
        if hosts.isDirectDownload(url), !isShowingPage {
            take(url)
            return .cancel
        }
        if let link = TakeoutLink(url, hosts: hosts) {
            queue.note(proofIn: url)
            if action.shouldPerformDownload {
                queue.add([link])
                return .cancel
            }
            clicked = link
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame, let url = response.response.url else { return .allow }
        let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        guard !response.canShowMIMEType || disposition.hasPrefix("attachment") else { return .allow }
        // A file from somewhere unexpected: take it only if a Takeout link led here.
        if clicked != nil || isFetchingLink {
            take(url)
        } else {
            message = "This window is for Google Takeout. To download anything else, add its link in the main window with Add Links."
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if !hosts.isSignIn(webView.url) { isShowingPage = false }
        guard isFetchingLink, let host = webView.url?.host?.lowercased(), hosts.entryHosts.contains(host) else { return }
        isFetchingLink = false
        queue.browserShowedPage()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let error = error as NSError
        // 102 is our own "stop here", and -999 is one page replacing another.
        guard error.code != 102, error.code != NSURLErrorCancelled else { return }
        message = error.localizedDescription
        if isFetchingLink, let id = queue.signInPart {
            // Offline, most likely. Ask again rather than leaving the queue stuck.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(15))
                if self?.queue.signInPart == id, self?.isFetchingLink == true { self?.fetchLink(for: id) }
            }
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    // MARK: WKUIDelegate

    /// Links that ask for a new window open in this one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        webView.load(action.request)
        return nil
    }
}

struct BrowserView: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
