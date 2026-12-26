// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: Epic (T3).

import OssoverKit
import SwiftUI
import WebKit

/// A sheet with Epic's own sign-in page. The user types the Epic password only into that page.
/// After sign-in, Epic shows a single-use code. The sheet reads it and gives it to `onCode`.
/// The page keeps cookies in memory only, and the sheet deletes them when it closes.
struct EpicSignInView: View {
    let onCode: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sign in to Epic Games").font(.headline)
                    Text("Type your password only on Epic's page below. Ossover does not see or keep it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            EpicWebView { code in
                onCode(code)
                dismiss()
            }
        }
        .frame(width: 560, height: 720)
    }
}

/// WKWebView on Epic's sign-in page. It catches the code in two ways: the JSON text of
/// `EpicSignIn.redirectURL`, or a jump to `localhost?code=`. The code is never logged.
struct EpicWebView: NSViewRepresentable {
    let onCode: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // Epic's page may refuse a browser it does not know. This name makes the view look like Safari.
        configuration.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: EpicSignIn.loginURL))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.stopLoading()
        view.configuration.websiteDataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                       modifiedSince: .distantPast) {}
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let onCode: (String) -> Void
        private var delivered = false

        init(onCode: @escaping (String) -> Void) {
            self.onCode = onCode
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            if let url = navigationAction.request.url, let code = EpicSignIn.code(fromLocalhost: url) {
                deliver(code)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let url = webView.url, EpicSignIn.isRedirectPage(url) else { return }
            webView.evaluateJavaScript("document.body.innerText") { [weak self] result, _ in
                guard let text = result as? String, let code = EpicSignIn.code(fromRedirectBody: text) else { return }
                MainActor.assumeIsolated { self?.deliver(code) }
            }
        }

        private func deliver(_ code: String) {
            guard !delivered else { return }
            delivered = true
            onCode(code)
        }
    }
}
