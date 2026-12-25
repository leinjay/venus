import SwiftUI
import WebKit

enum PerspectiveWebPhase: Equatable {
    case loading, ready, expired
    case failed(String)
}

@MainActor
enum PerspectiveWebSession {
    static func storage(for owner: RemoteProfile) -> WKWebsiteDataStore {
        let key = "venus.perspective.profile." + Data((RemoteAPI.origin + "|" + owner.accountId).utf8).venusDigest
        if let value = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: value) {
            return WKWebsiteDataStore(forIdentifier: id)
        }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return WKWebsiteDataStore(forIdentifier: id)
    }

    static func cookie(_ api: RemoteAPI) -> HTTPCookie? {
        let fields = ["Set-Cookie": "__Host-venus=\(api.cookie); Path=/; Secure; HttpOnly; SameSite=Lax"]
        return HTTPCookie.cookies(withResponseHeaderFields: fields, for: RemoteAPI.base).first {
            $0.name == "__Host-venus" && $0.value == api.cookie && $0.domain == RemoteAPI.base.host &&
                $0.isHTTPOnly && $0.isSecure && $0.path == "/"
        }
    }

    static func clear(_ api: RemoteAPI, owner: RemoteProfile) {
        let jar = storage(for: owner).httpCookieStore
        jar.getAllCookies { cookies in
            for cookie in cookies where cookie.name == "__Host-venus" && cookie.domain == RemoteAPI.base.host &&
                cookie.value == api.cookie {
                jar.delete(cookie)
            }
        }
    }
}

struct PerspectiveWebView: UIViewControllerRepresentable {
    let api: RemoteAPI
    let owner: RemoteProfile
    @Binding var phase: PerspectiveWebPhase
    let onOffline: () -> Void
    let onReading: (PerspectiveReading) -> Void
    let onWithdrawal: (String) -> Void

    func makeUIViewController(context: Context) -> Controller { Controller(self) }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.hostView = self }
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) { controller.stop() }

    @MainActor
    final class Controller: UIViewController, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
        var hostView: PerspectiveWebView
        private let site = PerspectiveSite(origin: RemoteAPI.base)
        private let domestic: PerspectiveDomestic
        private let web: WKWebView
        private let back = UIButton(type: .system)
        private var active = true
        private var timeout: Task<Void, Never>?
        private var checking: Task<Void, Never>?
        private var downloadTask: WKDownload?
        private var file: URL?
        private var pendingConfirm: ((Bool) -> Void)?

        init(_ hostView: PerspectiveWebView) {
            self.hostView = hostView
            domestic = PerspectiveDomestic(api: hostView.api, owner: hostView.owner)
            let config = WKWebViewConfiguration()
            config.userContentController.addScriptMessageHandler(domestic, contentWorld: .page, name: "venusDomestic")
            config.userContentController.addUserScript(WKUserScript(
                source: PerspectiveDomestic.bootstrap, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page
            ))
            config.websiteDataStore = PerspectiveWebSession.storage(for: hostView.owner)
            config.allowsInlineMediaPlayback = true
            config.allowsPictureInPictureMediaPlayback = true
            config.mediaTypesRequiringUserActionForPlayback = []
            config.userContentController.addUserScript(WKUserScript(
                source: PerspectiveBridge.script, injectionTime: .atDocumentEnd,
                forMainFrameOnly: true, in: .defaultClient
            ))
            web = WKWebView(frame: .zero, configuration: config)
            super.init(nibName: nil, bundle: nil)
            let bridge = PerspectiveBridge { [weak self] message in self?.receive(message) }
            web.configuration.userContentController.add(bridge, contentWorld: .defaultClient, name: "perspective")
        }

        required init?(coder: NSCoder) { return nil }

        override func viewDidLoad() {
            super.viewDidLoad()
            back.setTitle("‹ 返回视角", for: .normal)
            back.addTarget(self, action: #selector(returnToJournal), for: .touchUpInside)
            back.isHidden = true
            let barHeight = back.heightAnchor.constraint(equalToConstant: 44)
            barHeight.priority = .defaultHigh
            barHeight.isActive = true
            let stack = UIStackView(arrangedSubviews: [back, web])
            stack.axis = .vertical
            stack.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
            ])
            web.navigationDelegate = self
            web.uiDelegate = self
            web.allowsBackForwardNavigationGestures = true
            web.scrollView.contentInsetAdjustmentBehavior = .never
            web.scrollView.keyboardDismissMode = .interactive
            web.allowsLinkPreview = false
            guard let cookie = PerspectiveWebSession.cookie(hostView.api) else {
                Task { [weak self] in self?.fail("无法载入登录信息，请重新登录。") }
                return
            }
            // Set the cookie in WebKit before the first request, including module and media requests.
            web.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) { [weak self] in
                guard let self else { return }
                guard self.active else { return }
                self.openHome()
            }
        }

        private func openHome() {
            web.load(URLRequest(url: site.home, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25))
        }

        @objc private func returnToJournal() {
            if let entry = web.backForwardList.backList.last(where: { $0.url.path == self.site.home.path }) {
                web.go(to: entry)
            } else { openHome() }
        }

        func stop() {
            active = false
            timeout?.cancel()
            checking?.cancel()
            resolveConfirm(false)
            downloadTask?.cancel { _ in }
            discardFile()
            web.navigationDelegate = nil
            web.uiDelegate = nil
            web.configuration.userContentController.removeScriptMessageHandler(forName: "perspective", contentWorld: .defaultClient)
            domestic.stop()
            web.configuration.userContentController.removeScriptMessageHandler(forName: "venusDomestic", contentWorld: .page)
            web.stopLoading()
            web.pauseAllMediaPlayback()
        }

        private func fail(_ message: String = "请检查网络连接后重试，也可以先阅读本机保存的文章。") {
            guard active else { return }
            timeout?.cancel()
            web.pauseAllMediaPlayback()
            hostView.phase = .failed(message)
        }

        private func verifySession() {
            guard active, checking == nil else { return }
            timeout?.cancel()
            let api = hostView.api
            checking = Task { [weak self] in
                defer { self?.checking = nil }
                do {
                    _ = try await api.profile()
                    self?.fail("网页未能识别当前登录，请重试。")
                } catch RemoteFailure.expired {
                    if self?.active == true { self?.hostView.phase = .expired }
                } catch { self?.fail() }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard active, let url = action.request.url else { return decisionHandler(.cancel) }
            if action.targetFrame?.isMainFrame == false {
                return decisionHandler(site.allowsEmbed(url) ? .allow : .cancel)
            }
            switch site.destination(url) {
            case .page:
                if action.shouldPerformDownload { return decisionHandler(.download) }
                if action.targetFrame == nil {
                    decisionHandler(.cancel)
                    if action.sourceFrame.isMainFrame { webView.load(action.request) }
                } else { decisionHandler(.allow) }
            case .authentication:
                decisionHandler(.cancel)
                if action.targetFrame?.isMainFrame == true { verifySession() }
            case .external:
                decisionHandler(.cancel)
                if action.navigationType == .linkActivated, action.sourceFrame.isMainFrame {
                    UIApplication.shared.open(url)
                }
            case .blocked:
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            guard response.isForMainFrame else { return decisionHandler(.allow) }
            guard let http = response.response as? HTTPURLResponse, let url = http.url
            else { return decisionHandler(.cancel) }
            let destination = site.destination(url)
            if destination == .authentication || (destination == .page && http.statusCode == 401) {
                decisionHandler(.cancel)
                verifySession()
            } else if destination != .page {
                decisionHandler(.cancel)
            } else if http.statusCode >= 400 {
                decisionHandler(.cancel)
                fail(http.statusCode == 403 ? "当前账号无权访问此页面。" : "视角服务暂不可用（\(http.statusCode)）。")
            } else if !response.canShowMIMEType ||
                        http.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") == true {
                decisionHandler(.download)
            } else { decisionHandler(.allow) }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            timeout?.cancel()
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(35)) } catch { return }
                self?.fail("页面加载超时，请重试。")
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            back.isHidden = webView.url?.path == site.home.path
            if !back.isHidden || hostView.phase == .ready {
                timeout?.cancel()
                hostView.phase = .ready
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handleFailure(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handleFailure(error)
        }

        private func handleFailure(_ error: Error) {
            let failure = error as NSError
            if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled { return }
            // WebKit also reports a cancelled policy decision when opening a download or an external link.
            if ["WebKitErrorDomain", "WKErrorDomain"].contains(failure.domain) && failure.code == 102 { return }
            fail()
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            fail("页面已停止运行，请重新打开视角。")
        }

        private func receive(_ message: WKScriptMessage) {
            guard active, message.frameInfo.isMainFrame, let url = web.url,
                  site.destination(url) == .page, url.path == site.home.path,
                  message.frameInfo.securityOrigin.host == site.origin.host else { return }
            switch message.body as? String {
            case "ready":
                timeout?.cancel()
                hostView.phase = .ready
            case "offline":
                hostView.onOffline()
            case "withdrawn":
                if let id = PerspectiveSite.readingID(url) { hostView.onWithdrawal(id) }
            default:
                guard message.body is [String: Any], let id = PerspectiveSite.readingID(url),
                      let data = try? JSONSerialization.data(withJSONObject: message.body),
                      let reading = try? JSONDecoder().decode(PerspectiveReading.self, from: data),
                      reading.id == id else { return }
                hostView.onReading(reading)
            }
        }

        // The bookshelf and assistant use confirm() for destructive operations.
        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
            guard active, frame.isMainFrame, presentedViewController == nil, view.window != nil,
                  pendingConfirm == nil else { return completionHandler(false) }
            pendingConfirm = completionHandler
            let alert = UIAlertController(title: "视角", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { [weak self] _ in self?.resolveConfirm(false) })
            alert.addAction(UIAlertAction(title: "确定", style: .default) { [weak self] _ in self?.resolveConfirm(true) })
            present(alert, animated: true)
        }

        private func resolveConfirm(_ value: Bool) {
            let handler = pendingConfirm
            pendingConfirm = nil
            handler?(value)
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            accept(download)
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            accept(download)
        }

        private func accept(_ download: WKDownload) {
            timeout?.cancel()
            guard active, downloadTask == nil, file == nil else {
                download.cancel { _ in }
                notice("请先完成当前下载。")
                return
            }
            downloadTask = download
            download.delegate = self
        }

        func download(_ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse,
                      newRequest request: URLRequest, decisionHandler: @escaping (WKDownload.RedirectPolicy) -> Void) {
            decisionHandler(.cancel)
        }

        func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                      suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
            guard active, let url = response.url, site.destination(url) == .page,
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.mimeType != "text/html" else {
                completionHandler(nil)
                return
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let name = (suggestedFilename as NSString).lastPathComponent
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                file = folder.appendingPathComponent(["", ".", "..", "/"].contains(name) ? "下载" : name)
                completionHandler(file)
            } catch { completionHandler(nil) }
        }

        func downloadDidFinish(_ download: WKDownload) {
            downloadTask = nil
            shareWhenVisible()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            shareWhenVisible()
        }

        private func shareWhenVisible() {
            guard active, downloadTask == nil, let file, view.window != nil,
                  presentedViewController == nil else { return }
            let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            share.popoverPresentationController?.sourceView = web
            share.popoverPresentationController?.sourceRect = CGRect(x: web.bounds.midX, y: web.bounds.midY, width: 1, height: 1)
            share.completionWithItemsHandler = { [weak self] _, _, _, _ in self?.discardFile() }
            present(share, animated: true)
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            downloadTask = nil
            discardFile()
            notice("文件下载失败，请稍后重试。")
        }

        private func discardFile() {
            if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            file = nil
        }

        private func notice(_ message: String) {
            guard active, presentedViewController == nil, view.window != nil else { return }
            let alert = UIAlertController(title: "视角", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
        }
    }
}

// Isolate native messages from website scripts and third-party lesson frames.
@MainActor
private final class PerspectiveBridge: NSObject, WKScriptMessageHandler {
    private let receive: (WKScriptMessage) -> Void
    init(receive: @escaping (WKScriptMessage) -> Void) { self.receive = receive }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        receive(message)
    }

    static let script = #"""
    (() => {
        if (location.pathname !== '/venus_perspective/') return;
        const send = value => window.webkit.messageHandlers.perspective.postMessage(value);
        const view = document.getElementById('view');
        const actions = document.querySelector('.top-actions');
        if (actions) {
            const offline = document.createElement('button');
            offline.type = 'button';
            offline.className = 'small-button';
            offline.textContent = '离线';
            offline.setAttribute('aria-label', '离线阅读');
            offline.addEventListener('click', () => send('offline'));
            actions.prepend(offline);
        }
        if (!view) return;
        function rendered() {
            if (view.getAttribute('aria-busy') !== 'false') return;
            send('ready');
            const id = /^#\/read\/([A-Za-z0-9_-]{1,64})(?:\?|$)/.exec(location.hash)?.[1];
            if (!id) return;
            const article = view.querySelector('article.reading:not([data-private])');
            if (!article) {
                if (view.querySelector('.reading .empty h2')?.textContent === '本篇暂不可用' ||
                    view.querySelector('article.reading[data-private] .notice')?.textContent.includes('正文已过期或下架')) {
                    send('withdrawn');
                }
                return;
            }
            if (article.querySelector('[data-article]')?.dataset.article !== id) return;
            const text = selector => article.querySelector(selector)?.innerText.trim() || '';
            const title = text('header h1');
            const body = [text('.reader-commentary'), text('.reading-text')].filter(Boolean).join('\n\n');
            if (!title || !body || body.length > 1048576) return;
            send({id, title, body, section: text('header .kicker'), source: text('header .meta'),
                  link: article.querySelector('.reader-source a')?.href || null});
        }
        new MutationObserver(rendered).observe(view, {attributes: true, attributeFilter: ['aria-busy']});
        window.addEventListener('pageshow', event => { if (event.persisted) rendered(); });
        rendered();
    })();
    """#
}
