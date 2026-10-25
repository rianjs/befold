// Run against the shipped viewer in a visible WKWebView (no application preferences changed).
// Usage: swift scripts/benchmark-large-csv.swift Resources manifest.csv rendered|source [lines] [lineNumbers]
// Each JSON line reports synchronous work and time through the next painted frame separately.
import AppKit
import WebKit

guard CommandLine.arguments.count >= 4 else {
    fatalError("Usage: benchmark-large-csv.swift Resources CSV rendered|source [lines]")
}

let resources = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let csvURL = URL(fileURLWithPath: CommandLine.arguments[2])
let mode = CommandLine.arguments[3]
precondition(mode == "rendered" || mode == "source")
let lineLimit = CommandLine.arguments.count > 4 ? Int(CommandLine.arguments[4])! : 0
let lineNumbers = CommandLine.arguments.count > 5 ? CommandLine.arguments[5] == "true" : false
let fullText = try String(contentsOf: csvURL, encoding: .utf8)
    .replacingOccurrences(of: "\r\n", with: "\n")
    .replacingOccurrences(of: "\r", with: "\n")
/// The manifest fixture has no quoted newlines. Use 0 for other CSVs/full-file measurements.
let content = lineLimit > 0
    ? fullText.split(separator: "\n", omittingEmptySubsequences: false).prefix(lineLimit).joined(separator: "\n") + "\n"
    : fullText

final class Benchmark: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    let window: NSWindow

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window._mmdInitialZoom = 1;",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800), configuration: configuration)
        window = NSWindow(
            contentRect: webView.frame,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.title = "Befold CSV performance experiment — \(mode), \(lineLimit == 0 ? "all" : String(lineLimit)) lines"
        window.contentView = webView
        webView.navigationDelegate = self
        window.orderFrontRegardless()
    }

    func emit(_ value: Any) {
        let data = try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        FileHandle.standardOutput.write(data + Data([10]))
    }

    func fail(_ error: Any) -> Never {
        emit(["error": String(describing: error)])
        exit(1)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        fail("Web content process terminated")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail(error)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            do {
                emit([
                    "mode": mode,
                    "lines": lineLimit,
                    "lineNumbers": lineNumbers,
                    "bytes": content.utf8.count,
                    "os": ProcessInfo.processInfo.operatingSystemVersionString,
                ])
                try await measure(
                    "render",
                    body: "setViewMode(mode); setLineNumbers(lineNumbers); await render(content, 'csv', ',');",
                    arguments: ["mode": mode, "content": content, "lineNumbers": lineNumbers]
                )
                if ProcessInfo.processInfo.environment["BEFOLD_BENCHMARK_RENDER_ONLY"] == "1" {
                    window.orderOut(nil)
                    exit(0)
                }
                try await measure("open-find", body: "_mmdOpenFind();")
                // A common one-character query exposes per-hit DOM work; narrow it as a user types.
                for query in ["s", "si", "sig", "signal", "SignalFT", "not-present-in-manifest-xyz", ""] {
                    try await measure(
                        "query:" + query,
                        body: "const input = document.getElementById('mmd-find-input'); input.value = query; input.dispatchEvent(new Event('input', {bubbles: true}));",
                        arguments: ["query": query]
                    )
                }
                try await measure(
                    "query:github",
                    body: "const input = document.getElementById('mmd-find-input'); input.value = 'github'; input.dispatchEvent(new Event('input', {bubbles: true}));"
                )
                if let path = ProcessInfo.processInfo.environment["BEFOLD_BENCHMARK_SNAPSHOT"] {
                    let image = try await webView.takeSnapshot(configuration: nil)
                    guard let tiff = image.tiffRepresentation,
                          let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
                    else {
                        fail("Could not encode WebKit snapshot")
                    }
                    try png.write(to: URL(fileURLWithPath: path))
                }
                try await measure("next", body: "document.getElementById('mmd-find-next').click();")
                try await measure("previous", body: "document.getElementById('mmd-find-prev').click();")
                try await measure("verify-last-match", body: """
                document.getElementById('mmd-find-prev').click();
                // Let the existing smooth-scroll animation settle before testing its destination.
                await new Promise(resolve => setTimeout(resolve, 500));
                const [current, total] = document.getElementById('mmd-find-count').textContent.split('/');
                if (current !== total) throw new Error('Previous from first did not reach last match');
                const native = CSS.highlights?.get('mmd-find-match-current');
                let rect;
                if (native) {
                    const match = [...native][0];
                    const range = document.createRange();
                    range.setStart(match.startContainer, match.startOffset);
                    range.setEnd(match.endContainer, match.endOffset);
                    rect = range.getBoundingClientRect();
                } else {
                    rect = document.querySelector('.mmd-find-match-current').getBoundingClientRect();
                }
                const viewport = (document.querySelector('#diagram-wrap.code-body pre code') || document.querySelector('.viewer')).getBoundingClientRect();
                if (rect.bottom < viewport.top || rect.top > viewport.bottom) throw new Error('Last match is outside viewport');
                """)
                try await measure("verify-append", body: """
                const input = document.getElementById('mmd-find-input');
                input.value = 'BefoldPerformanceTail';
                input.dispatchEvent(new Event('input'));
                if (document.getElementById('mmd-find-count').textContent !== '0/0') throw new Error('Unexpected sentinel');
                appendChunk('BefoldPerformanceTail\\n', 'csv', ',');
                if (document.getElementById('mmd-find-count').textContent !== '1/1') throw new Error('Appended row was not searchable');
                """)
                try await measure("close-find", body: "_mmdCloseFind();")
                try await measure(
                    "scroll-bottom",
                    body: "const target = document.querySelector('#diagram-wrap.code-body pre code') || document.querySelector('.viewer'); target.scrollTop = target.scrollHeight;"
                )
                try await measure("verify-features", body: """
                setViewMode('source'); setLineNumbers(false);
                await render('name,path,amount\\nAlpha,src/app.ts,1234\\nBeta,src/file.ts,-1\\n', 'csv', ',');
                _mmdOpenFind();
                const wrap = document.getElementById('diagram-wrap');
                const original = wrap.innerHTML;
                const input = document.getElementById('mmd-find-input');
                input.blur();
                const selected = wrap.querySelector('span').firstChild;
                const selection = document.getSelection();
                selection.setBaseAndExtent(selected, 0, selected, 2);
                const query = text => { input.value = text; input.dispatchEvent(new Event('input')); };
                const check = (ok, message) => { if (!ok) throw new Error(message); };
                check(selection.toString() === 'na', 'Could not establish document selection');
                query('src/');
                check(document.getElementById('mmd-find-count').textContent === '1/2', 'path match count');
                check(wrap.querySelectorAll('.befold-path-ref').length === 2, 'path annotations survive');
                if (CSS.highlights?.has('mmd-find-match')) {
                    check(wrap.innerHTML === original, 'native search changed source markup');
                    check(CSS.highlights.get('mmd-find-match').size === 2, 'native ranges missing');
                    check(selection.toString() === 'na', 'native find changed text selection');
                }
                document.getElementById('mmd-find-next').click();
                check(document.getElementById('mmd-find-count').textContent === '2/2', 'next match');
                document.getElementById('mmd-find-regex').click();
                query('1234\\\\nBeta');
                check(document.getElementById('mmd-find-count').textContent === '1/1', 'multiline source regex');
                document.getElementById('mmd-find-regex').click();
                query('alpha');
                document.getElementById('mmd-find-case').click();
                check(document.getElementById('mmd-find-count').textContent === '0/0', 'case-sensitive search');
                document.getElementById('mmd-find-case').click();
                _mmdCloseFind();
                setViewMode('rendered');
                await render('name,path,amount\\nAlpha,src/app.ts,1234\\nBeta,src/file.ts,-1\\n', 'csv', ',');
                check(document.querySelectorAll('tbody tr').length === 2, 'rendered rows');
                check(document.querySelectorAll('.csv-resize-handle').length === 3, 'resize handles');
                check(document.querySelector('.csv-num') !== null, 'numeric formatting');
                """)
                window.orderOut(nil)
                exit(0)
            } catch {
                fail(error)
            }
        }
    }

    @MainActor
    func measure(_ name: String, body: String, arguments: [String: Any] = [:]) async throws {
        emit(["starting": name])
        let script = """
        const start = performance.now();
        \(body)
        const workMs = performance.now() - start;
        const layoutStart = performance.now();
        const height = document.getElementById('diagram-wrap').getBoundingClientRect().height;
        const layoutMs = performance.now() - layoutStart;
        await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
        const frameMs = performance.now() - start;
        return {workMs, layoutMs, frameMs, height,
            elements: document.getElementById('diagram-wrap').querySelectorAll('*').length,
            rows: document.getElementById('diagram-wrap').querySelectorAll('tr').length,
            pathRefs: document.querySelectorAll('.befold-path-ref').length,
            textLength: document.getElementById('diagram-wrap').textContent.length,
            marks: document.querySelectorAll('mark.mmd-find-match').length,
            nativeMatches: CSS.highlights?.get('mmd-find-match')?.size || 0,
            count: document.getElementById('mmd-find-count').textContent,
            customHighlights: typeof Highlight !== 'undefined' && typeof StaticRange !== 'undefined' && !!CSS.highlights,
            phases: globalThis.benchmarkPhases || null};
        """
        let result: Any? = try await withCheckedThrowingContinuation { continuation in
            webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { result in
                continuation.resume(with: result)
            }
        }
        emit(["operation": name, "result": result ?? NSNull()])
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let benchmark = Benchmark()
benchmark.webView.loadFileURL(resources.appendingPathComponent("viewer.html"), allowingReadAccessTo: resources)
DispatchQueue.main.asyncAfter(deadline: .now() + 180) { benchmark.fail("180 second benchmark timeout") }
app.run()
