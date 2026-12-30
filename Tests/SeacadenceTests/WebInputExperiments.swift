import AppKit
import Testing
import WebKit

/// An app-owned WebKit editor, independent of Accessibility and the clipboard.
/// Only the local document has a focused element. No window is created.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SEACADENCE_WEB_TESTS"] == "1"), .serialized)
struct WebInputExperiments {
    private static let html = """
    <!doctype html>
    <meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; base-uri 'none'; form-action 'none'">
    <input id="input" type="text" autocomplete="off" spellcheck="false">
    <textarea id="textarea" spellcheck="false"></textarea>
    <div id="contenteditable" contenteditable="true" spellcheck="false"></div>
    """

    private struct Observation: Decodable {
        let value: String
        let model: String
        let before: Int
        let inputs: Int
        let trusted: Bool
        let inputType: String?
    }

    private enum Failure: Error { case loadTimeout, missingObservation }

    @Test(arguments: ["input", "textarea", "contenteditable"])
    func editorEvents(field: String) async throws {
        _ = NSApplication.shared
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 200), configuration: config)
        defer { web.stopLoading() }
        web.loadHTMLString(Self.html, baseURL: nil)
        let deadline = ContinuousClock.now + .seconds(10)
        while web.isLoading {
            guard ContinuousClock.now < deadline else { throw Failure.loadTimeout }
            try await Task.sleep(for: .milliseconds(10))
        }

        // The page maintains a separate model, updated only by its input listener.
        let focused = try await web.callAsyncJavaScript("""
            const el = document.getElementById(id);
            const key = el.isContentEditable ? 'textContent' : 'value';
            el.focus();
            const state = { model: '[replace]', before: 0, inputs: 0, trusted: true };
            el[key] = state.model;
            el.addEventListener('beforeinput', e => {
                state.before++;
                state.trusted &&= e.isTrusted;
                if (window.blockEdit) e.preventDefault();
            });
            el.addEventListener('input', e => {
                state.inputs++;
                state.model = el[key];
                state.trusted &&= e.isTrusted;
                state.inputType = e.inputType;
            });
            window.snapshot = () => JSON.stringify({ ...state, value: el[key] });
            window.prepare = block => {
                el[key] = state.model;
                window.blockEdit = block;
                state.before = 0;
                if (el.isContentEditable) {
                    getSelection().setBaseAndExtent(el.firstChild, 1, el.firstChild, 8);
                } else {
                    el.setSelectionRange(1, 8);
                }
            };
            el[key] = '[Привет]';
            return document.activeElement.id;
            """, arguments: ["id": field], contentWorld: .page)
        try #require(focused as? String == field)
        let direct = try await observe(web)
        #expect(direct.value == "[Привет]")
        #expect(direct.model == "[replace]")
        #expect(direct.before == 0)
        #expect(direct.inputs == 0)

        // Exercise WebKit's own AppKit editor. No synthetic DOM or system events.
        let editor = try #require(web as? NSTextInputClient)
        let selection = NSRange(location: NSNotFound, length: 0)
        _ = try await web.evaluateJavaScript("prepare(true)")
        editor.insertText("Привет", replacementRange: selection)
        let blocked = try await observe(web) { $0.before > 0 }
        #expect(blocked.before > 0)
        #expect(blocked.trusted)
        #expect(blocked.value == "[replace]")
        #expect(blocked.model == "[replace]")
        #expect(blocked.inputs == 0)

        _ = try await web.evaluateJavaScript("prepare(false)")
        editor.insertText("Привет", replacementRange: selection)
        let edited = try await observe(web) { $0.inputs > 0 }
        #expect(edited.value == "[Привет]")
        #expect(edited.model == edited.value)
        #expect(edited.before > 0)
        #expect(edited.inputs == 1)
        #expect(edited.trusted)
        #expect(edited.inputType == "insertText")
        #expect(web.window == nil)
    }

    private func observe(_ web: WKWebView, until ready: (Observation) -> Bool = { _ in true }) async throws -> Observation {
        let deadline = ContinuousClock.now + .seconds(3)
        while true {
            guard let json = try await web.evaluateJavaScript("snapshot()") as? String else {
                throw Failure.missingObservation
            }
            let state = try JSONDecoder().decode(Observation.self, from: Data(json.utf8))
            if ready(state) || ContinuousClock.now >= deadline { return state }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
