import AppKit
import Foundation
import SwiftUI
import Testing
import WebKit
import GTDCore
@testable import GmailGTD

private let embeddedPixel = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII="

private func originalFixture(html: String? = nil) throws -> GmailThread {
    let body = html ?? "Plain <not markup>\nSecond line"
    let message: [String: Any] = ["id": "m", "threadId": "t", "payload": [
        "mimeType": html == nil ? "text/plain" : "text/html",
        "headers": [["name": "Subject", "value": "Synthetic preview"], ["name": "From", "value": "Sender"]],
        "body": ["data": Data(body.utf8).base64EncodedString()]
    ]]
    return try JSONDecoder().decode(GmailThread.self, from: JSONSerialization.data(withJSONObject: ["id": "t", "messages": [message]]))
}

@MainActor private func loadedPreview(_ thread: GmailThread, configuration: WKWebViewConfiguration = WKWebViewConfiguration()) async throws -> OriginalEmailWebView {
    try await loadedPreviewDocument(OriginalEmailDocument.document(for: thread), configuration: configuration)
}

@MainActor private func loadedPreviewDocument(_ html: String, configuration: WKWebViewConfiguration = WKWebViewConfiguration()) async throws -> OriginalEmailWebView {
    _ = NSApplication.shared
    let webView = OriginalEmailWebView(configuration: configuration)
    webView.setFrameSize(NSSize(width: 640, height: 480))
    webView.loadPreview(html)
    let deadline = Date().addingTimeInterval(15)
    while webView.isLoading && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
    #expect(!webView.isLoading, "Local synthetic preview must finish loading")
    let readyDeadline = Date().addingTimeInterval(5)
    var ready = false
    repeat {
        ready = try await webView.evaluateJavaScript("Array.from(document.querySelectorAll('iframe[data-email-html]')).every(f => f.dataset.loaded && f.contentDocument?.readyState === 'complete')") as? Bool == true
        if ready { break }
        try await Task.sleep(for: .milliseconds(20))
    } while Date() < readyDeadline
    #expect(ready, "Native sandbox population must finish")
    return webView
}

@Test @MainActor func originalRendersRichLayoutAndEmbeddedImagesOnWhiteInDarkMode() async throws {
    let thread = try originalFixture(html: """
        <html><head><style>@media(prefers-color-scheme:dark){body{background:black;color:white}}</style></head>
        <body style="background:black!important;color:white!important;color-scheme:dark"><table style="width:100%"><tr><td><b>Rich message</b><img id="pixel" src="\(embeddedPixel)"></td></tr></table></body></html>
        """)
    let webView = try await loadedPreview(thread)
    #expect(webView.appearance?.name == .aqua)
    #expect(webView.underPageBackgroundColor.usingColorSpace(.sRGB) == NSColor.white.usingColorSpace(.sRGB))
    #expect(!webView.configuration.defaultWebpagePreferences.allowsContentJavaScript)
    #expect(!webView.configuration.websiteDataStore.isPersistent)
    let rendered = try await webView.evaluateJavaScript("""
        (() => {
            const frame = document.querySelector('iframe'), doc = frame.contentDocument;
            return doc.querySelector('table b').textContent === 'Rich message'
                && doc.querySelector('#pixel').naturalWidth === 1
                && getComputedStyle(doc.body).backgroundColor === 'rgb(255, 255, 255)'
                && getComputedStyle(doc.body).color === 'rgb(17, 17, 17)'
                && !doc.defaultView.matchMedia('(prefers-color-scheme: dark)').matches
                && frame.clientHeight >= doc.body.scrollHeight;
        })()
        """)
    #expect(rendered as? Bool == true)
    // A local light appearance is kept even if the app window is dark.
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = webView
    #expect(webView.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua)
    window.contentView = nil
}

@Test(arguments: [false, true]) @MainActor
func originalRepairsDescendantContrastWithoutFlatteningDarkPanels(darkWindow: Bool) async throws {
    let thread = try originalFixture(html: """
        <html><body style="background:#000;color:#fff">
        <p id="white" style="color:white!important">Explicit white text</p>
        <div style="color:#fff"><span id="inherited">Inherited white text</span></div>
        <table><tr><td id="cell" style="color:#fafafa">Light table text</td></tr></table>
        <a id="link" href="https://example.test" style="color:#fff">White link</a>
        <p id="fill" style="color:#111;-webkit-text-fill-color:white!important">White text fill</p>
        <div style="background:#111;color:white"><span id="panel">Readable dark panel</span></div>
        <p id="brand" style="color:#123456">Readable brand colour</p>
        <p id="alpha" style="color:rgba(255,255,255,.8)">Translucent white text</p>
        <p id="gray" style="background:#777;color:white">Mid-tone panel needs true black</p>
        <p id="hidden" style="color:transparent">Intentionally hidden text</p>
        </body></html>
        """)
    let webView = try await loadedPreview(thread)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: darkWindow ? .darkAqua : .aqua)
    window.contentView = webView
    defer { window.contentView = nil }
    for width in [640, 280] {
        webView.setFrameSize(NSSize(width: width, height: 480))
        webView.resizeMessages()
        let readable = try await webView.evaluateJavaScript("""
            (() => {
                const doc = document.querySelector('iframe').contentDocument;
                const style = id => doc.defaultView.getComputedStyle(doc.getElementById(id));
                return ['white', 'inherited', 'cell', 'link', 'alpha'].every(id => style(id).color === 'rgb(17, 17, 17)')
                    && style('fill').webkitTextFillColor === 'rgb(17, 17, 17)'
                    && style('panel').color === 'rgb(255, 255, 255)'
                    && style('brand').color === 'rgb(18, 52, 86)'
                    && style('gray').color === 'rgb(0, 0, 0)'
                    && style('hidden').color === 'rgba(0, 0, 0, 0)'
                    && doc.defaultView.getComputedStyle(doc.body).backgroundColor === 'rgb(255, 255, 255)'
                    && doc.querySelector('#panel').parentElement.style.background === 'rgb(17, 17, 17)';
            })()
            """)
        #expect(readable as? Bool == true, "White-surface text must be readable without destroying sender panels")
    }
}

@Test @MainActor func originalBodyOnlyHeightTracksWidthWithoutClippingOrGrowingForever() async throws {
    let thread = try originalFixture(html: "<p>" + String(repeating: "Synthetic body text. ", count: 100) + "</p>")
    let message = try #require(thread.messages?.first)
    let webView = try await loadedPreviewDocument(OriginalEmailDocument.document(for: message))
    var measured: CGFloat?
    webView.contentHeightChanged = { measured = $0 }
    var heights: [CGFloat] = []
    for width in [CGFloat(640), 180, 640] {
        measured = nil
        webView.setFrameSize(NSSize(width: width, height: 1))
        webView.resizeMessages()
        let deadline = Date().addingTimeInterval(5)
        while measured == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let height = try #require(measured)
        webView.setFrameSize(NSSize(width: width, height: height))
        let fits = try await webView.evaluateJavaScript("""
            (() => {
                const frame = document.querySelector('iframe'), doc = frame.contentDocument;
                return !document.querySelector('h1') && frame.clientHeight >= doc.body.scrollHeight
                    && document.body.getBoundingClientRect().height <= \(height);
            })()
            """)
        #expect(fits as? Bool == true)
        heights.append(height)
    }
    #expect(heights[1] > heights[0])
    #expect(heights[2] == heights[0])
}

@Test @MainActor func originalKeepsPlainTextReadableAcrossReloadAndResize() async throws {
    let webView = try await loadedPreview(originalFixture())
    let text = try await webView.evaluateJavaScript("document.querySelector('pre').textContent")
    #expect(text as? String == "Plain <not markup>\nSecond line")
    let html = try originalFixture(html: "<p>Replacement message</p>")
    webView.loadPreview(OriginalEmailDocument.document(for: html))
    let deadline = Date().addingTimeInterval(15)
    while webView.isLoading && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
    #expect(!webView.isLoading)
    webView.setFrameSize(NSSize(width: 280, height: 480))
    let rendered = try await webView.evaluateJavaScript("document.querySelector('iframe').contentDocument.body.textContent")
    #expect((rendered as? String)?.contains("Replacement message") == true)
}

@Test @MainActor func originalNavigationOnlyAllowsLocalLoadOrExplicitSafeLinks() {
    let decide = OriginalPreviewDelegate.decision
    #expect(decide(OriginalPreviewDelegate.documentURL, .other, true, true) == .allow)
    #expect(decide(OriginalPreviewDelegate.documentURL, .other, true, false) == .cancel)
    #expect(decide(URL(string: "about:blank"), .other, false, false) == .allow)
    for url in ["https://example.test", "http://example.test", "mailto:a@example.test"] {
        #expect(decide(URL(string: url), .linkActivated, false, false) == .openExternally)
        #expect(decide(URL(string: url), .other, true, false) == .cancel)
        #expect(decide(URL(string: url), .formSubmitted, false, false) == .cancel)
    }
    for url in ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,hello", "custom-app:action"] {
        #expect(decide(URL(string: url), .linkActivated, false, false) == .cancel)
        #expect(decide(URL(string: url), .other, false, false) == .cancel)
    }
}

@MainActor private final class PreviewResourceProbe: NSObject, WKURLSchemeHandler {
    var requests = 0
    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        requests += 1
        urlSchemeTask.didFailWithError(URLError(.resourceUnavailable))
    }
    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}

@Test @MainActor func originalBlocksScriptsNestedFramesAndRemoteImages() async throws {
    let probe = PreviewResourceProbe()
    let configuration = WKWebViewConfiguration()
    configuration.setURLSchemeHandler(probe, forURLScheme: "preview-resource")
    let thread = try originalFixture(html: """
        <script>document.body.dataset.executed='yes';top.document.body.innerHTML='replaced'</script>
        <meta http-equiv="Content-Security-Policy" content="default-src * 'unsafe-inline'">
        <style>body { background-image: url(https://example.invalid/tracker); }</style>
        <img id="remote" src="preview-resource://host/pixel">
        <link rel="stylesheet" href="preview-resource://host/style.css">
        <iframe src="preview-resource://host/frame"></iframe>
        <p id="safe">Safe body</p>
        """)
    let webView = try await loadedPreview(thread, configuration: configuration)
    let safe = try await webView.evaluateJavaScript("""
        (() => {
            const doc = document.querySelector('iframe').contentDocument;
            return !doc.body.dataset.executed && document.querySelector('h1').textContent === 'Synthetic preview'
                && doc.querySelector('#safe').textContent === 'Safe body'
                && doc.querySelector('#remote').naturalWidth === 0
                && (!doc.querySelector('iframe').contentDocument
                    || !doc.querySelector('iframe').contentDocument.body.textContent.includes('Nested frame'));
        })()
        """)
    #expect(safe as? Bool == true)
    #expect(probe.requests == 0)
    // Positive control: the same transport sees a request when the test supplies a
    // local document WITHOUT the email CSP. No HTTP service or network is involved.
    webView.loadPreview("<html><body><img src='preview-resource://host/control'></body></html>")
    let deadline = Date().addingTimeInterval(5)
    while probe.requests == 0 && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
    #expect(probe.requests == 1)

}

@MainActor private func previewDescendant(in view: NSView) -> OriginalEmailWebView? {
    if let webView = view as? OriginalEmailWebView { return webView }
    return view.subviews.lazy.compactMap { previewDescendant(in: $0) }.first
}

@Test @MainActor func switchingSummaryAndOriginalPreservesDarkSurroundings() async throws {
    _ = NSApplication.shared
    var settings = CategorisationSettings()
    settings.jevEnabled = false
    let model = AppModel(signedIn: true, settings: settings, folder: .today, loadJevToken: { nil })
    model.detail = try originalFixture(html: "<p>Rich original</p>")
    model.chooseTab(.original)
    let hosting = NSHostingView(rootView: ThreadDetailView().environment(model).environment(\.colorScheme, .dark))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = hosting
    defer { window.contentView = nil }
    for tab in [DetailTab.original, .summary, .original] {
        model.chooseTab(tab)
        let deadline = Date().addingTimeInterval(5)
        repeat {
            hosting.layoutSubtreeIfNeeded()
            if (previewDescendant(in: hosting) != nil) == (tab == .original) { break }
            try await Task.sleep(for: .milliseconds(20))
        } while Date() < deadline
        #expect(hosting.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        if tab == .original {
            let webView = try #require(previewDescendant(in: hosting))
            #expect(webView.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua)
            #expect(webView.underPageBackgroundColor.usingColorSpace(.sRGB) == NSColor.white.usingColorSpace(.sRGB))
        } else {
            #expect(previewDescendant(in: hosting) == nil)
        }
    }
}
