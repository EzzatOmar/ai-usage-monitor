import SwiftUI
import WebKit

/// One temporary browser per sign-in attempt. Closing it leaves the current connection intact.
@MainActor
struct MeliousLoginView: View {
    let onConnected: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var login = WKWebsiteDataStore.nonPersistent()
    @State private var host = "melious.ai"
    @State private var connecting = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Sign in to Melious").font(.headline)
                Spacer()
                Text(self.host).foregroundStyle(.secondary)
            }
            Text("After signing in, choose Connect to save the Melious session in this app for usage checks. If your sign-in provider blocks this window, try the email link option.")
                .font(.callout)
            MeliousLoginBrowser(login: self.login, host: self.$host, error: self.$error)
                .disabled(self.connecting)
            HStack {
                if let error = self.error {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
                Spacer()
                if self.connecting { ProgressView().controlSize(.small) }
                Button("Cancel") { self.dismiss() }.keyboardShortcut(.cancelAction)
                Button("Connect") {
                    self.connecting = true
                    self.error = nil
                    Task { await self.connect() }
                }
                .buttonStyle(.borderedProminent)
            }
            .disabled(self.connecting)
        }
        .padding()
        .frame(width: 620, height: 620)
        .interactiveDismissDisabled(self.connecting)
    }

    private func connect() async {
        defer { self.connecting = false }
        do {
            try await MeliousSessionStore.shared.connect(from: self.login)
            self.onConnected()
            self.dismiss()
        } catch ProviderErrorState.authNeeded, ProviderErrorState.tokenExpired {
            self.error = "Finish signing in to Melious, then choose Connect."
        } catch {
            self.error = "Could not verify the Melious session. Try again."
        }
    }
}

private struct MeliousLoginBrowser: NSViewRepresentable {
    let login: WKWebsiteDataStore
    @Binding var host: String
    @Binding var error: String?

    func makeCoordinator() -> Coordinator { Coordinator(browser: self) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = self.login
        let browser = WKWebView(frame: .zero, configuration: config)
        browser.navigationDelegate = context.coordinator
        browser.load(URLRequest(url: URL(string: "https://melious.ai/login?redirect=/account/subscription")!))
        return browser
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let browser: MeliousLoginBrowser

        init(browser: MeliousLoginBrowser) { self.browser = browser }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.targetFrame?.isMainFrame == true else { return .allow }
            return action.request.url?.scheme == "https" ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            self.browser.host = webView.url?.host ?? ""
            self.browser.error = nil
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard (error as? URLError)?.code != .cancelled else { return }
            self.browser.error = "Could not load the sign-in page. Close this window and try again."
        }
    }
}
