import AppKit
import SwiftUI
import WebKit
import GTDCore

struct OriginalEmailPreview: NSViewRepresentable {
    private let html: String
    private var contentHeightChanged: ((CGFloat) -> Void)?

    init(thread: GmailThread) {
        html = OriginalEmailDocument.document(for: thread)
    }

    init(message: GmailMessage, contentHeightChanged: @escaping (CGFloat) -> Void) {
        html = OriginalEmailDocument.document(for: message)
        self.contentHeightChanged = contentHeightChanged
    }

    func makeNSView(context: Context) -> OriginalEmailWebView {
        OriginalEmailWebView()
    }

    func updateNSView(_ webView: OriginalEmailWebView, context: Context) {
        webView.contentHeightChanged = contentHeightChanged
        webView.loadPreview(html)
    }
}

/// Native headers/actions stay outside untrusted HTML, above each measured message body.
struct OriginalMessagePreview: View {
    let message: GmailMessage
    @State private var height: CGFloat = 1

    var body: some View {
        OriginalEmailPreview(message: message) { height = $0 }
            .frame(height: height)
    }
}

/// Private, ephemeral and always light; never changes the surrounding SwiftUI appearance.
@MainActor final class OriginalEmailWebView: WKWebView {
    private let previewDelegate = OriginalPreviewDelegate()
    private var document: String?
    var contentHeightChanged: ((CGFloat) -> Void)?

    init(configuration: WKWebViewConfiguration = WKWebViewConfiguration()) {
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

    // A measured body has no independent viewport: MessagesView's native scroll
    // view owns scrolling for both headers and bodies. WebKit's internal content
    // view otherwise consumes wheel events even when its document fits exactly.
    private var nativeScrollView: NSScrollView? {
        contentHeightChanged == nil ? nil : enclosingScrollView
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        hitTest(point, for: NSApp.currentEvent?.type)
    }

    func hitTest(_ point: NSPoint, for eventType: NSEvent.EventType?) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        // Intercept wheel events before they reach WebKit's private descendants.
        // All other events retain WebKit hit testing (links, selection, menus).
        return eventType == .scrollWheel && nativeScrollView != nil ? self : hit
    }

    override func scrollWheel(with event: NSEvent) {
        if let scrollView = nativeScrollView {
            // Preserve precise deltas, gesture phases and momentum; do not synthesize
            // another event or forward it through WebKit's responder chain.
            scrollView.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = frame.width != newSize.width
        super.setFrameSize(newSize)
        if widthChanged { resizeMessages() }
    }

    func resizeMessages(attempt: Int = 0) {
        // App-injected JavaScript only. WebKit removes srcdoc when content JavaScript
        // is disabled, so native code populates the blank sandbox instead. Neither
        // document.write nor resizing enables email scripts (sandbox + CSP + preferences).
        evaluateJavaScript("""
        (() => {
            // The white root can invalidate sender colours intended for a dark body.
            // Repair only insufficient text contrast; retain readable brand colours and
            // white text on dark descendant panels. Include WebKit's separate text fill.
            function repairContrast(doc) {
                const style = element => doc.defaultView.getComputedStyle(element);
                const rgba = value => {
                    const parts = value.match(/[\\d.]+/g)?.map(Number);
                    return parts && parts.length >= 3 ? [...parts.slice(0, 3), parts[3] ?? 1] : null;
                };
                const over = (front, back) => front.slice(0, 3).map((c, i) => c * front[3] + back[i] * (1 - front[3]));
                const luminance = rgb => rgb.map(c => {
                    c /= 255;
                    return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
                }).reduce((sum, c, i) => sum + c * [0.2126, 0.7152, 0.0722][i], 0);
                const contrast = (a, b) => (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
                // Parents precede children: inherited colours are checked again against
                // each child's own effective background, including translucent panels.
                const backgrounds = new Map();
                for (const element of [doc.documentElement, ...doc.documentElement.querySelectorAll('*')]) {
                    const computed = style(element);
                    const parentBackground = backgrounds.get(element.parentElement) ?? [255, 255, 255];
                    const background = over(rgba(computed.backgroundColor) ?? [0, 0, 0, 0], parentBackground);
                    backgrounds.set(element, background);
                    const light = luminance(background);
                    const replacement = contrast(luminance([17, 17, 17]), light) >= 4.5 ? '#111'
                        : contrast(1, light) >= 4.5 ? '#fff' : '#000';
                    for (const property of ['color', '-webkit-text-fill-color']) {
                        const foreground = rgba(computed.getPropertyValue(property));
                        // Intentionally transparent text may be a sender's hidden preheader.
                        if (foreground && foreground[3] > 0 && contrast(luminance(over(foreground, background)), light) < 4.5) {
                            element.style.setProperty(property, replacement, 'important');
                        }
                    }
                }
            }
            function resize(frame) {
                const doc = frame.contentDocument;
                if (!doc || !doc.body) return;
                doc.documentElement.style.setProperty('color-scheme', 'only light', 'important');
                for (const element of [doc.documentElement, doc.body]) {
                    element.style.setProperty('background-color', '#fff', 'important');
                    element.style.setProperty('color', '#111', 'important');
                }
                repairContrast(doc);
                frame.style.height = '1px';
                frame.style.height = Math.max(doc.documentElement.scrollHeight, doc.body.scrollHeight) + 'px';
            }
            for (const frame of document.querySelectorAll('iframe[data-email-html]')) {
                const doc = frame.contentDocument;
                if (!doc) continue;
                if (!frame.dataset.loaded) {
                    frame.dataset.loaded = 'true';
                    doc.open();
                    doc.write(frame.getAttribute('data-email-html'));
                    doc.close();
                }
                resize(frame);
            }
            return {
                height: document.body.getBoundingClientRect().height,
                ready: Array.from(document.querySelectorAll('iframe[data-email-html]')).every(frame =>
                    frame.contentDocument && Array.from(frame.contentDocument.images).every(image => image.complete))
            };
        })()
        """) { [weak self] result, error in
            // Content event handlers are disabled too. Retry natively while embedded
            // images decode so tall images cannot leave their frame clipped.
            guard error == nil, let measurement = result as? [String: Any] else { return }
            if let height = measurement["height"] as? Double, height.isFinite {
                self?.contentHeightChanged?(max(1, ceil(height)))
            }
            guard measurement["ready"] as? Bool == false, attempt < 50 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.resizeMessages(attempt: attempt + 1)
            }
        }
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
