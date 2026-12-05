import AppKit
import Foundation
import SwiftUI
import Testing
import WebKit
import GTDCore
@testable import GmailGTD

// These tests share NSApplication and create WebKit content processes. Run them
// sequentially so UI startup/layout does not starve the suite's async model tests.
@Suite(.serialized) struct OriginalEmailPreviewTests {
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

    @MainActor private final class OriginalScrollProbe: NSScrollView {
        var received: [NSEvent] = []
        override func scrollWheel(with event: NSEvent) { received.append(event) }
    }

    @Test @MainActor func measuredOriginalRoutesOnlyWheelEventsToItsNativeScrollView() async throws {
        let thread = try originalFixture(html: "<p>Body <a href='https://example.test'>Link</a></p>")
        let message = try #require(thread.messages?.first)
        let webView = try await loadedPreviewDocument(OriginalEmailDocument.document(for: message))
        let scrollView = OriginalScrollProbe(frame: NSRect(x: 0, y: 0, width: 640, height: 300))
        scrollView.documentView = webView
        let point = NSPoint(x: 100, y: 100)
        let ordinaryHit = try #require(webView.hitTest(point, for: .leftMouseDown))
        // A standalone preview must retain WebKit's own scrolling.
        #expect(webView.hitTest(point, for: .scrollWheel) === ordinaryHit)
        webView.contentHeightChanged = { _ in }
        #expect(webView.hitTest(point, for: .scrollWheel) === webView)
        #expect(webView.hitTest(point, for: .leftMouseDown) === ordinaryHit)
        #expect(webView.hitTest(point, for: .mouseMoved) === ordinaryHit)
        #expect(webView.hitTest(NSPoint(x: -10, y: -10), for: .scrollWheel) == nil)
        for delta in [Int32(-120), 120] {
            let cgEvent = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                              wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0))
            let event = try #require(NSEvent(cgEvent: cgEvent))
            webView.scrollWheel(with: event)
            #expect(scrollView.received.last === event, "Forward the original event unchanged, in both directions")
        }
        #expect(scrollView.received.count == 2, "Do not deliver wheel events twice")
        scrollView.documentView = nil
        // A detached measured preview must not swallow scrolling without a native owner.
        #expect(webView.hitTest(point, for: .scrollWheel) === webView.hitTest(point, for: .leftMouseDown))
    }

    @MainActor private func originalPreviews(in view: NSView) -> [OriginalEmailWebView] {
        if let preview = view as? OriginalEmailWebView { return [preview] }
        return view.subviews.flatMap { originalPreviews(in: $0) }
    }

    @Test(.serialized, arguments: [false, true]) @MainActor
    func longOriginalConversationFitsNativeScrollerAndReachesBothEnds(rich: Bool) async throws {
        _ = NSApplication.shared
        let line = "Synthetic message text for scrolling and wrapping. "
        let body = rich
            ? "<p>" + String(repeating: line, count: 200) + "</p><p id='bottom'>Bottom marker</p>"
            : String(repeating: line + "\n", count: 300) + "Bottom marker"
        let messages: [[String: Any]] = (0..<2).map { index in
            ["id": "m\(index)", "threadId": "t", "payload": [
                "mimeType": rich ? "text/html" : "text/plain",
                "headers": [["name": "Subject", "value": "Synthetic scrolling"], ["name": "From", "value": "Sender \(index)"]],
                "body": ["data": Data(body.utf8).base64EncodedString()]
            ]]
        }
        let thread = try JSONDecoder().decode(GmailThread.self, from: JSONSerialization.data(withJSONObject: ["id": "t", "messages": messages]))
        var settings = CategorisationSettings()
        settings.jevEnabled = false
        let model = AppModel(signedIn: false, settings: settings, folder: .today, loadJevToken: { nil })
        let hosting = NSHostingView(rootView: MessagesView(thread: thread).environment(model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        defer { window.contentView = nil }
        var heights: [CGFloat] = []
        for width in [CGFloat(640), 320, 640] {
            window.setContentSize(NSSize(width: width, height: 480))
            let deadline = Date().addingTimeInterval(10)
            var previews: [OriginalEmailWebView] = []
            var previousHeights: [CGFloat] = []
            var stable = 0
            repeat {
                hosting.layoutSubtreeIfNeeded()
                previews = originalPreviews(in: hosting).sorted {
                    let left = $0.convert($0.bounds, to: hosting).midY
                    let right = $1.convert($1.bounds, to: hosting).midY
                    return hosting.isFlipped ? left < right : left > right
                }
                let currentHeights = previews.map { $0.frame.height }
                if previews.count == 2 && previews.allSatisfy({ !$0.isLoading && $0.frame.height > 1000 && $0.frame.width <= width }) {
                    stable = currentHeights == previousHeights ? stable + 1 : 0
                    if stable >= 5 { break }
                } else {
                    stable = 0
                }
                previousHeights = currentHeights
                try await Task.sleep(for: .milliseconds(50))
            } while Date() < deadline
            #expect(stable >= 5, "Both measured bodies must settle into the native layout")
            let first = try #require(previews.first)
            let last = try #require(previews.last)
            let scrollView = try #require(first.enclosingScrollView)
            #expect(last.enclosingScrollView === scrollView)
            let document = try #require(scrollView.documentView)
            #expect(document.bounds.height > scrollView.contentSize.height * 4)
            for preview in previews {
                let metrics = try await preview.evaluateJavaScript("""
                    (() => {
                        const frame = document.querySelector('iframe');
                        const bottom = frame
                            ? frame.getBoundingClientRect().top + frame.contentDocument.getElementById('bottom').getBoundingClientRect().bottom
                            : document.querySelector('pre').getBoundingClientRect().bottom;
                        return { bottom, nativeHeight: \(preview.bounds.height), viewportWidth: innerWidth,
                            nativeWidth: \(preview.bounds.width), paneWidth: \(width),
                            fits: bottom <= \(preview.bounds.height) && (!frame || frame.clientHeight >= frame.contentDocument.body.scrollHeight) };
                    })()
                    """) as? [String: Any]
                #expect(metrics?["fits"] as? Bool == true, "The final body line must fit: \(String(describing: metrics))")
            }
            // Exercise actual MessagesView geometry, not just the HTML's scrollHeight.
            let bottom = last.convert(NSRect(x: 0, y: last.isFlipped ? last.bounds.maxY - 2 : 0, width: 2, height: 2), to: document)
            document.scrollToVisible(bottom)
            #expect(scrollView.contentView.documentVisibleRect.intersects(bottom))
            let top = first.convert(NSRect(x: 0, y: first.isFlipped ? 0 : first.bounds.maxY - 2, width: 2, height: 2), to: document)
            document.scrollToVisible(top)
            #expect(scrollView.contentView.documentVisibleRect.intersects(top))
            heights.append(document.bounds.height)
        }
        #expect(heights[1] > heights[0], "Narrowing the pane must remeasure wrapped content")
        #expect(abs(heights[2] - heights[0]) < 2, "Widening again must not leave a clipped or ever-growing body")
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
}
