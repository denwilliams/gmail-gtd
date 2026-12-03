import AppKit
import SwiftUI
import WebKit
import GTDCore

struct OriginalEmailPreview: NSViewRepresentable {
    let thread: GmailThread

    func makeNSView(context: Context) -> OriginalEmailWebView {
        OriginalEmailWebView()
    }

    func updateNSView(_ webView: OriginalEmailWebView, context: Context) {
        webView.loadPreview(OriginalEmailDocument.document(for: thread))
    }
}

/// Private, ephemeral and always light; never changes the surrounding SwiftUI appearance.
@MainActor final class OriginalEmailWebView: WKWebView {
    private let previewDelegate = OriginalPreviewDelegate()
    private var document: String?

    init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        super.init(frame: .zero, configuration: configuration)
        navigationDelegate = previewDelegate
        appearance = NSAppearance(named: .aqua)
        underPageBackgroundColor = .white
        allowsBackForwardNavigationGestures = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func loadPreview(_ html: String) {
        guard document != html else { return }
        document = html
        previewDelegate.awaitingInitialDocument = true
        // A fixed non-network origin identifies our locally created message frames.
        // loadHTMLString supplies every byte locally; this URL is never requested.
        loadHTMLString(html, baseURL: OriginalPreviewDelegate.documentURL)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = frame.width != newSize.width
        super.setFrameSize(newSize)
        if widthChanged { resizeMessages() }
    }

    func resizeMessages() {
        // App-injected JavaScript only. WebKit removes srcdoc when content JavaScript
        // is disabled, so native code populates the blank sandbox instead. Neither
        // document.write nor resizing enables email scripts (sandbox + CSP + preferences).
        evaluateJavaScript("""
        (() => {
            function resize(frame) {
                const doc = frame.contentDocument;
                if (!doc || !doc.body) return;
                frame.style.height = '1px';
                frame.style.height = Math.max(doc.documentElement.scrollHeight, doc.body.scrollHeight) + 'px';
            }
            for (const frame of document.querySelectorAll('iframe[data-email-html]')) {
                const doc = frame.contentDocument;
                if (!doc) continue;
                if (!frame.dataset.loaded) {
                    frame.dataset.loaded = 'true';
                    frame.addEventListener('load', () => resize(frame));
                    doc.open();
                    doc.write(frame.getAttribute('data-email-html'));
                    doc.close();
                }
                resize(frame);
            }
        })()
        """, completionHandler: nil)
    }
}

@MainActor final class OriginalPreviewDelegate: NSObject, WKNavigationDelegate {
    static let documentURL = URL(string: "https://original.gmail-gtd.invalid/")!
    var awaitingInitialDocument = false

    enum Decision: Equatable { case allow, cancel, openExternally }

    static func decision(url: URL?, type: WKNavigationType, mainFrame: Bool, initial: Bool) -> Decision {
        guard let url else { return .cancel }
        if type == .linkActivated, ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            return .openExternally
        }
        // Only the locally generated document and inert blank message frames can load.
        if type == .other {
            if mainFrame && initial && url == documentURL { return .allow }
            if !mainFrame && url.absoluteString == "about:blank" { return .allow }
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        let mainFrame = navigationAction.targetFrame?.isMainFrame == true
        let decision = Self.decision(url: navigationAction.request.url, type: navigationAction.navigationType,
                                     mainFrame: mainFrame, initial: awaitingInitialDocument)
        if decision == .allow && mainFrame { awaitingInitialDocument = false }
        decisionHandler(decision == .allow ? .allow : .cancel)
        if decision == .openExternally, let url = navigationAction.request.url { NSWorkspace.shared.open(url) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        (webView as? OriginalEmailWebView)?.resizeMessages()
    }
}
