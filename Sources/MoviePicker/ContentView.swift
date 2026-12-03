import SafariServices
import SwiftUI
import UIKit
import WebKit

/// The site the app wraps.
enum Site {
    static let home = URL(string: "https://moviepickerquiz.com/en/") ?? URL(fileURLWithPath: "/")
    static let host = "moviepickerquiz.com"
    private static let lastPageKey = "lastPage"

    static func isSite(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased() else { return false }
        return host == Site.host || host.hasSuffix("." + Site.host)
    }

    /// The page to open on launch: the last page viewed, or the home page.
    static var startPage: URL {
        if let saved = UserDefaults.standard.string(forKey: lastPageKey),
           let url = URL(string: saved), isSite(url) {
            return url
        }
        return home
    }

    /// The quiz home page ("/en/", "/en/#home"). #archive and #list count as
    /// their own pages, so the back button shows there.
    static func isHomePage(_ url: URL) -> Bool {
        guard isSite(url) else { return false }
        let path = url.path.isEmpty ? "/" : url.path
        let fragment = url.fragment ?? ""
        return ["/", "/en", "/en/"].contains(path) && (fragment.isEmpty || fragment == "home")
    }

    static func remember(_ url: URL) {
        guard isSite(url) else { return }
        UserDefaults.standard.set(url.absoluteString, forKey: lastPageKey)
    }
}

/// Shared between the web view and the SwiftUI back button.
@MainActor
@Observable
final class Browser {
    var canGoBack = false
    var isHome = true
    weak var webView: WKWebView?

    /// Shown on every page but the home page, even with no history
    /// (for example right after the app reopens on a film page).
    var showsBack: Bool { canGoBack || !isHome }

    /// Goes back in history; with no history, goes up one level using the
    /// site's breadcrumb ("Home › Comedy › Forrest Gump" goes to Comedy),
    /// or to the home page if the page has no breadcrumb.
    func goBack() {
        guard let webView else { return }
        if webView.canGoBack {
            webView.goBack()
            return
        }
        webView.evaluateJavaScript(Scripts.breadcrumbParent) { [weak webView] result, _ in
            let target = (result as? String).flatMap(URL.init(string:)).flatMap { Site.isSite($0) ? $0 : nil }
            webView?.load(URLRequest(url: target ?? Site.home))
        }
    }
}

struct ContentView: View {
    @State private var browser = Browser()

    var body: some View {
        ZStack(alignment: .leading) {
            WebView(url: Site.startPage, browser: browser)
                .ignoresSafeArea(edges: .bottom)

            if browser.showsBack {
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
                .padding(.leading, 10)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: browser.showsBack)
        .background(Color.black)
    }
}

/// WKWebView showing moviepickerquiz.com, with "Open in Stremio" and
/// "Open in Nuvio" buttons injected on film pages and on film cards in lists.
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

        context.coordinator.webView = webView
        browser.webView = webView
        context.coordinator.watchWebView(webView)
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        weak var webView: WKWebView?
        let browser: Browser
        private var backObservation: NSKeyValueObservation?
        private var urlObservation: NSKeyValueObservation?

        init(browser: Browser) {
            self.browser = browser
        }

        /// Shows the back button only when there's a page to go back to, and
        /// remembers the current page (including #archive and #list views)
        /// so the app reopens there.
        func watchWebView(_ webView: WKWebView) {
            backObservation = webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
                let canGoBack = view.canGoBack
                Task { @MainActor in
                    self?.browser.canGoBack = canGoBack
                }
            }
            urlObservation = webView.observe(\.url, options: [.initial, .new]) { [weak self] view, _ in
                guard let url = view.url else { return }
                Site.remember(url)
                let isHome = Site.isHomePage(url)
                Task { @MainActor in
                    self?.browser.isHome = isHome
                }
            }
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

            // Trailers (YouTube) open in a sheet inside the app.
            if navigationAction.navigationType == .linkActivated && isTrailer(url) {
                playTrailer(url)
                return .cancel
            }

            // Links to other sites (IMDb, Wikipedia) open in Safari.
            if navigationAction.navigationType == .linkActivated && !Site.isSite(url) {
                openOutside(url)
                return .cancel
            }
            return .allow
        }

        // Links with target="_blank": site pages stay in the app, trailers open
        // in the in-app sheet, others go to Safari.
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url {
                if Site.isSite(url) {
                    webView.load(URLRequest(url: url))
                } else if isTrailer(url) {
                    playTrailer(url)
                } else {
                    openOutside(url)
                }
            }
            return nil
        }

        private func isTrailer(_ url: URL) -> Bool {
            guard let host = url.host?.lowercased() else { return false }
            return host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be"
        }

        /// Finds the trailer video and plays it in the app's own player sheet.
        /// Falls back to the Safari sheet if no video is found.
        private func playTrailer(_ url: URL) {
            Task {
                if let videoID = await Trailer.videoID(for: url), let top = topViewController() {
                    top.present(TrailerPlayerController(videoID: videoID), animated: true)
                } else {
                    presentInApp(url)
                }
            }
        }

        private func topViewController() -> UIViewController? {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            guard var top = scenes.first?.keyWindow?.rootViewController else { return nil }
            while let next = top.presentedViewController {
                top = next
            }
            return top
        }

        /// Shows a page in a Safari sheet over the app; swipe down or tap Done to close.
        private func presentInApp(_ url: URL) {
            guard let top = topViewController() else {
                openOutside(url)
                return
            }
            let safari = SFSafariViewController(url: url)
            safari.preferredControlTintColor = UIColor(red: 245 / 255, green: 192 / 255, blue: 74 / 255, alpha: 1)
            safari.preferredBarTintColor = UIColor(red: 11 / 255, green: 10 / 255, blue: 15 / 255, alpha: 1)
            safari.dismissButtonStyle = .done
            top.present(safari, animated: true)
        }

        private func openOutside(_ url: URL) {
            Task {
                _ = await UIApplication.shared.open(url)
            }
        }
    }
}

/// Finds a YouTube video ID for a trailer link.
enum Trailer {
    static func videoID(for url: URL) async -> String? {
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let host = url.host?.lowercased() ?? ""

        // Direct video links: youtu.be/<id> and youtube.com/watch?v=<id>.
        if host == "youtu.be" {
            return valid(String(url.path.dropFirst()))
        }
        if let id = parts?.queryItems?.first(where: { $0.name == "v" })?.value {
            return valid(id)
        }

        // The site links to a search ("… trailer"): take the first video result.
        guard url.path.hasPrefix("/results") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let html = String(data: data, encoding: .utf8),
              // "videoRenderer" is a normal result; ads at the top use other names.
              let range = html.range(of: #""videoRenderer":\{"videoId":"[A-Za-z0-9_-]{11}""#, options: .regularExpression) else {
            return nil
        }
        let match = String(html[range])
        return valid(String(match.suffix(12).dropLast(1)))
    }

    private static func valid(_ id: String) -> String? {
        id.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil ? id : nil
    }
}

/// A sheet that plays one YouTube video. Nothing plays until you tap play.
/// Swipe down to close.
final class TrailerPlayerController: UIViewController, WKNavigationDelegate {
    private let videoID: String
    private var webView: WKWebView?

    init(videoID: String) {
        self.videoID = videoID
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 11 / 255, green: 10 / 255, blue: 15 / 255, alpha: 1)

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.navigationDelegate = self
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            webView.heightAnchor.constraint(equalTo: webView.widthAnchor, multiplier: 9.0 / 16.0)
        ])
        self.webView = webView

        // The embed needs a real site as the page origin, or YouTube refuses to play it.
        let html = """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body{margin:0;height:100%;background:transparent}iframe{border:0;width:100%;height:100%}</style>
        </head><body>
        <iframe src="https://www.youtube.com/embed/\(videoID)?playsinline=1&rel=0&modestbranding=1"
          allow="encrypted-media; picture-in-picture; fullscreen" allowfullscreen
          referrerpolicy="strict-origin-when-cross-origin"></iframe>
        </body></html>
        """
        webView.loadHTMLString(html, baseURL: Site.home)
    }

    // Keep the player in place: links inside it (YouTube logo, "Watch on
    // YouTube") open outside the app instead of replacing the video.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        if isMainFrame && navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
            Task {
                _ = await UIApplication.shared.open(url)
            }
            return .cancel
        }
        return .allow
    }
}

enum Scripts {
    /// The link one level up in the page's breadcrumb ("Home › Comedy ›
    /// Forrest Gump" gives the Comedy link), or null if there is none.
    static let breadcrumbParent = #"""
    (function () {
      var boxes = document.querySelectorAll('nav, div, ol, ul, p');
      for (var i = boxes.length - 1; i >= 0; i--) {
        var box = boxes[i];
        var text = box.textContent || '';
        if (text.length > 200 || text.indexOf('\u203A') === -1) continue;
        var links = box.querySelectorAll('a[href]');
        if (!links.length) continue;
        var first = links[0].getAttribute('href') || '';
        if (!/^(\/|\/en\/?|https?:\/\/[^\/]*moviepickerquiz\.com\/(en\/?)?)$/.test(first)) continue;
        return links[links.length - 1].href;
      }
      return null;
    })();
    """#

    /// - Film pages (/film/<slug>/): a bottom bar with "Open in Stremio" and
    ///   "Open in Nuvio", using the IMDb ID from the page's IMDb link (or a
    ///   Cinemeta lookup by title and year).
    /// - Film cards in lists, highlights and "Movies like" rows: two small round
    ///   buttons (Stremio ▶ and Nuvio N). On tap, the card's film page is read
    ///   for its IMDb ID, then the app opens.
    static let openButtons = #"""
    (function () {
      if (window.__mpqOpenButtons) return;
      window.__mpqOpenButtons = true;

      var BAR_ID = 'mpq-open-bar';
      var CARD_MARK = 'data-mpq-open';
      var STREMIO_COLOR = '#7b5bf5';
      var lastPath = null;
      var token = 0;
      var idCache = {};

      function stremioLink(id) { return 'stremio:///detail/movie/' + id + '/' + id; }
      function nuvioLink(id) { return 'nuvio://meta?type=movie&id=' + id; }

      function isFilmPath(path) {
        return /\/film\/[^\/?#]+\/?$/.test(path);
      }

      function idFromHtml(root) {
        var link = root.querySelector('a[href*="imdb.com/title/tt"]');
        if (!link) return null;
        var match = link.getAttribute('href').match(/tt\d+/);
        return match ? match[0] : null;
      }

      function lookUp(info) {
        if (!info || !info.name) return Promise.resolve(null);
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

      // Title and year from a film slug like "the-matrix-1999".
      function infoFromSlug(slug) {
        var match = slug.match(/^(.*)-(\d{4})$/);
        var words = (match ? match[1] : slug).replace(/-/g, ' ');
        return { name: words, year: match ? match[2] : '' };
      }

      // ---- Film page bar ----

      function removeBar() {
        var old = document.getElementById(BAR_ID);
        if (old) old.remove();
        if (document.body) document.body.style.paddingBottom = '';
      }

      function barButton(label, href, background, color) {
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
        bar.appendChild(barButton('Open in Stremio', stremioLink(id), STREMIO_COLOR, '#fff'));
        bar.appendChild(barButton('Open in Nuvio', nuvioLink(id), '#ffffff', '#111'));
        document.body.appendChild(bar);
        document.body.style.paddingBottom = '96px';
      }

      function checkFilmPage() {
        // Once per page: the site can change pages without a full load.
        if (location.pathname === lastPath || !document.body) return;
        lastPath = location.pathname;
        removeBar();
        if (!isFilmPath(location.pathname)) return;

        var mine = ++token;
        var id = idFromHtml(document);
        if (id) {
          showBar(id);
          return;
        }
        var h1 = document.querySelector('h1');
        var text = h1 ? h1.textContent.trim() : '';
        var match = text.match(/^(.*?)\s*\((\d{4})\)\s*$/);
        var info = match ? { name: match[1], year: match[2] } : infoFromSlug(location.pathname.split('/').filter(Boolean).pop() || '');
        lookUp(info).then(function (found) {
          if (found && mine === token && location.pathname === lastPath) showBar(found);
        });
      }

      // ---- Buttons on film cards ----

      function idForCard(href) {
        var slugMatch = href.match(/\/film\/([^\/?#]+)/);
        if (!slugMatch) return Promise.resolve(null);
        var slug = slugMatch[1];
        if (idCache[slug]) return Promise.resolve(idCache[slug]);
        return fetch(href, { credentials: 'same-origin' })
          .then(function (res) { return res.ok ? res.text() : ''; })
          .then(function (html) {
            var match = html.match(/imdb\.com\/title\/(tt\d+)/);
            return match ? match[1] : lookUp(infoFromSlug(slug));
          })
          .catch(function () { return lookUp(infoFromSlug(slug)); })
          .then(function (id) {
            if (id) idCache[slug] = id;
            return id;
          });
      }

      function cardButton(label, title, background, color, makeLink, card) {
        var b = document.createElement('span');
        b.setAttribute('role', 'button');
        b.setAttribute('aria-label', title);
        b.textContent = label;
        b.style.cssText = [
          'width:32px', 'height:32px', 'border-radius:16px', 'display:flex',
          'align-items:center', 'justify-content:center', 'cursor:pointer',
          'font:700 14px -apple-system,system-ui,sans-serif', 'line-height:1',
          'background:' + background, 'color:' + color,
          'box-shadow:0 2px 8px rgba(0,0,0,0.5)', 'transition:opacity .15s'
        ].join(';');
        b.addEventListener('click', function (event) {
          event.preventDefault();
          event.stopPropagation();
          if (b.dataset.busy) return;
          b.dataset.busy = '1';
          b.style.opacity = '0.5';
          idForCard(card.href).then(function (id) {
            delete b.dataset.busy;
            b.style.opacity = '1';
            if (id) {
              location.href = makeLink(id);
            } else {
              b.style.background = '#e5484d';
              setTimeout(function () { b.style.background = background; }, 1200);
            }
          });
        }, true);
        return b;
      }

      function addCardButtons() {
        var cards = document.querySelectorAll('a[href*="/film/"]:not([' + CARD_MARK + '])');
        for (var i = 0; i < cards.length; i++) {
          var card = cards[i];
          if (!isFilmPath(new URL(card.href, location.href).pathname)) {
            card.setAttribute(CARD_MARK, 'skip');
            continue;
          }
          // Only real cards (with a box), not plain text links. Hidden cards
          // (e.g. in a tab not shown yet) are checked again on the next tick.
          var rect = card.getBoundingClientRect();
          if (rect.width < 80 || rect.height < 50) continue;
          card.setAttribute(CARD_MARK, '1');
          if (getComputedStyle(card).position === 'static') card.style.position = 'relative';

          var holder = document.createElement('span');
          holder.style.cssText = 'position:absolute;top:6px;right:6px;z-index:5;display:flex;gap:6px';
          holder.appendChild(cardButton('▶', 'Open in Stremio', STREMIO_COLOR, '#fff', stremioLink, card));
          holder.appendChild(cardButton('N', 'Open in Nuvio', '#ffffff', '#111', nuvioLink, card));
          card.appendChild(holder);
        }
      }

      function tick() {
        checkFilmPage();
        addCardButtons();
      }

      tick();
      setInterval(tick, 1000);
    })();
    """#
}
