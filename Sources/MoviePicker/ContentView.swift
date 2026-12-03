import SwiftUI
import UIKit
import WebKit

/// The site the app wraps.
enum Site {
    static let home = URL(string: "https://moviepickerquiz.com/en/") ?? URL(fileURLWithPath: "/")
    static let host = "moviepickerquiz.com"
}

/// Shared between the web view and the SwiftUI back button.
@MainActor
@Observable
final class Browser {
    var canGoBack = false
    weak var webView: WKWebView?

    func goBack() {
        webView?.goBack()
    }
}

struct ContentView: View {
    @State private var browser = Browser()

    var body: some View {
        ZStack(alignment: .topLeading) {
            WebView(url: Site.home, browser: browser)
                .ignoresSafeArea(edges: .bottom)

            if browser.canGoBack {
                Button {
                    browser.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.15), lineWidth: 1))
                        .shadow(color: .black.opacity(0.4), radius: 6, y: 2)
                }
                .accessibilityLabel("Back")
                .padding(.leading, 12)
                .padding(.top, 6)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: browser.canGoBack)
        .background(Color.black)
    }
}

/// WKWebView showing moviepickerquiz.com, with "Open in Stremio" and
/// "Open in Nuvio" buttons injected on each film page.
struct WebView: UIViewRepresentable {
    let url: URL
    let browser: Browser

    func makeCoordinator() -> Coordinator {
        Coordinator(browser: browser)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.userContentController.addUserScript(
            WKUserScript(source: Scripts.openButtons, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        )

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black

        let refresh = UIRefreshControl()
        refresh.addTarget(context.coordinator, action: #selector(Coordinator.reload(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refresh

        context.coordinator.webView = webView
        browser.webView = webView
        context.coordinator.watchBackHistory(of: webView)
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        weak var webView: WKWebView?
        let browser: Browser
        private var backObservation: NSKeyValueObservation?

        init(browser: Browser) {
            self.browser = browser
        }

        /// Shows the back button only when there's a page to go back to.
        func watchBackHistory(of webView: WKWebView) {
            backObservation = webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
                let canGoBack = view.canGoBack
                Task { @MainActor in
                    self?.browser.canGoBack = canGoBack
                }
            }
        }

        @objc func reload(_ sender: UIRefreshControl) {
            webView?.reload()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.scrollView.refreshControl?.endRefreshing()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            webView.scrollView.refreshControl?.endRefreshing()
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .allow }
            let scheme = url.scheme?.lowercased() ?? ""

            // stremio://, nuvio:// and any other app link: hand to iOS.
            if scheme != "http" && scheme != "https" && scheme != "about" && scheme != "data" && scheme != "blob" {
                openOutside(url)
                return .cancel
            }

            // Links to other sites (IMDb, Wikipedia, YouTube) open in Safari.
            if navigationAction.navigationType == .linkActivated && !isSite(url) {
                openOutside(url)
                return .cancel
            }
            return .allow
        }

        // Links with target="_blank": keep site pages in the app, others go to Safari.
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url {
                if isSite(url) {
                    webView.load(URLRequest(url: url))
                } else {
                    openOutside(url)
                }
            }
            return nil
        }

        private func isSite(_ url: URL) -> Bool {
            guard let host = url.host?.lowercased() else { return false }
            return host == Site.host || host.hasSuffix("." + Site.host)
        }

        private func openOutside(_ url: URL) {
            Task {
                _ = await UIApplication.shared.open(url)
            }
        }
    }
}

enum Scripts {
    /// On film pages (/film/<slug>/), reads the IMDb ID from the page's IMDb
    /// link (or looks it up in Stremio's Cinemeta catalog by title and year) and
    /// shows a bar with "Open in Stremio" and "Open in Nuvio" buttons.
    static let openButtons = #"""
    (function () {
      if (window.__mpqOpenButtons) return;
      window.__mpqOpenButtons = true;

      var BAR_ID = 'mpq-open-bar';
      var lastPath = null;
      var token = 0;

      function isFilmPage() {
        return /\/film\/[^\/]+\/?$/.test(location.pathname);
      }

      function idFromLinks() {
        var link = document.querySelector('a[href*="imdb.com/title/tt"]');
        if (!link) return null;
        var match = link.getAttribute('href').match(/tt\d+/);
        return match ? match[0] : null;
      }

      function titleAndYear() {
        var h1 = document.querySelector('h1');
        if (!h1) return null;
        var text = h1.textContent.trim();
        var match = text.match(/^(.*?)\s*\((\d{4})\)\s*$/);
        if (match) return { name: match[1], year: match[2] };
        var slug = location.pathname.match(/-(\d{4})\/?$/);
        return { name: text, year: slug ? slug[1] : '' };
      }

      function lookUp(info) {
        var url = 'https://v3-cinemeta.strem.io/catalog/movie/top/search=' +
          encodeURIComponent(info.name) + '.json';
        return fetch(url)
          .then(function (res) { return res.ok ? res.json() : { metas: [] }; })
          .then(function (data) {
            var metas = (data && data.metas) || [];
            var hit = metas.find(function (meta) {
              var year = String(meta.releaseInfo || meta.year || '').slice(0, 4);
              return info.year && year === info.year;
            });
            if (!hit && !info.year) hit = metas[0];
            return hit && /^tt\d+$/.test(hit.id || '') ? hit.id : null;
          })
          .catch(function () { return null; });
      }

      function removeBar() {
        var old = document.getElementById(BAR_ID);
        if (old) old.remove();
        document.documentElement.style.removeProperty('--mpq-bar-space');
        if (document.body) document.body.style.paddingBottom = '';
      }

      function button(label, href, background, color) {
        var a = document.createElement('a');
        a.href = href;
        a.textContent = label;
        a.style.cssText = [
          'flex:1', 'display:flex', 'align-items:center', 'justify-content:center',
          'min-height:48px', 'border-radius:14px', 'font:600 16px -apple-system,system-ui,sans-serif',
          'text-decoration:none', 'background:' + background, 'color:' + color
        ].join(';');
        return a;
      }

      function showBar(id) {
        removeBar();
        var bar = document.createElement('div');
        bar.id = BAR_ID;
        bar.style.cssText = [
          'position:fixed', 'left:12px', 'right:12px',
          'bottom:calc(12px + env(safe-area-inset-bottom))',
          'z-index:2147483647', 'display:flex', 'gap:10px', 'padding:10px',
          'border-radius:20px', 'background:rgba(20,20,24,0.92)',
          '-webkit-backdrop-filter:blur(12px)', 'backdrop-filter:blur(12px)',
          'box-shadow:0 6px 24px rgba(0,0,0,0.45)'
        ].join(';');
        bar.appendChild(button('Open in Stremio', 'stremio:///detail/movie/' + id, '#7b5bf5', '#fff'));
        bar.appendChild(button('Open in Nuvio', 'nuvio://meta?type=movie&id=' + id, '#ffffff', '#111'));
        document.body.appendChild(bar);
        document.body.style.paddingBottom = '96px';
      }

      function check() {
        // Once per page: the site can change pages without a full load.
        if (location.pathname === lastPath || !document.body) return;
        lastPath = location.pathname;
        removeBar();
        if (!isFilmPage()) return;

        var mine = ++token;
        var id = idFromLinks();
        if (id) {
          showBar(id);
          return;
        }
        var info = titleAndYear();
        if (!info) return;
        lookUp(info).then(function (found) {
          if (found && mine === token && location.pathname === lastPath) showBar(found);
        });
      }

      check();
      setInterval(check, 1000);
    })();
    """#
}
