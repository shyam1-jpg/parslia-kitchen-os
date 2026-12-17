import SwiftUI
import StoreKit
import WebKit
import AuthenticationServices

struct RootView: View {
    @EnvironmentObject private var store: SubscriptionStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var showPlans = false
    @State private var voiceAccessMessage: VoiceInputAccessMessage?

    var body: some View {
        NavigationStack {
            ParsliaWebView(
                url: URL(string: "https://parslia-kitchen-os-667132.onhercules.app/")!,
                entitlement: store.tier,
                hasAIImageBooster: store.hasAIImageBooster,
                signedTransactions: store.signedTransactions,
                onAccountTokenChanged: { store.setAccountToken($0) },
                onPurchaseRequested: { showPlans = true },
                onVoiceAccessNeedsSettings: { voiceAccessMessage = $0 }
            )
                .navigationTitle("Parslia")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        HStack(spacing: 8) {
                            ParsliaBrandMark(size: 30)
                            Text("Parslia")
                                .font(.headline)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(store.tier == .free ? "View plans" : "Manage plan") { showPlans = true }
                    }
                }
                .sheet(isPresented: $showPlans) { PaywallView() }
                .alert(
                    voiceAccessMessage?.title ?? "Voice input",
                    isPresented: voiceAccessAlertIsPresented
                ) {
                    if voiceAccessMessage?.showsSettingsButton == true {
                        Button("Open Settings") { VoiceInputSettings.open() }
                    }
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(voiceAccessMessage?.body ?? "")
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        Task {
                            if store.products.isEmpty { await store.loadProducts() }
                            await store.refreshEntitlements()
                        }
                    }
                }
        }
    }

    private var voiceAccessAlertIsPresented: Binding<Bool> {
        Binding(
            get: { voiceAccessMessage != nil },
            set: { if !$0 { voiceAccessMessage = nil } }
        )
    }
}

struct ParsliaBrandMark: View {
    let size: CGFloat

    var body: some View {
        Image("ParsliaBrand")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct ParsliaWebView: UIViewRepresentable {
    static let appHost = "parslia-kitchen-os-667132.onhercules.app"
    static let microphoneHandlerName = "parsliaMicrophone"
    static var voiceInputScript: String {
        VoiceInputScript.source(appHost: appHost, handlerName: microphoneHandlerName)
    }

    static func authenticationCallbackURL(_ callback: URL) -> URL? {
        guard callback.scheme == "parslia", callback.host == "auth",
              callback.path == "/callback", callback.user == nil,
              callback.password == nil, callback.port == nil,
              var destination = URLComponents(url: callback, resolvingAgainstBaseURL: false) else { return nil }
        destination.scheme = "https"
        destination.host = appHost
        destination.path = "/auth/callback"
        return destination.url
    }

    let url: URL
    let entitlement: EntitlementTier
    let hasAIImageBooster: Bool
    let signedTransactions: [String]
    let onAccountTokenChanged: (UUID?) -> Void
    let onPurchaseRequested: () -> Void
    let onVoiceAccessNeedsSettings: (VoiceInputAccessMessage) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            entitlement: entitlement,
            hasAIImageBooster: hasAIImageBooster,
            signedTransactions: signedTransactions,
            onAccountTokenChanged: onAccountTokenChanged,
            onPurchaseRequested: onPurchaseRequested,
            onVoiceAccessNeedsSettings: onVoiceAccessNeedsSettings
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let initialEntitlement = Self.entitlementJavaScript(
            entitlement: entitlement,
            hasAIImageBooster: hasAIImageBooster,
            signedTransactions: signedTransactions
        ) ?? ""
        let purchaseBridge = WKUserScript(
            source: """
            if (window.location.hostname === "\(Self.appHost)") {
                window.ParsliaNativeStorefront = 'apple';
                \(initialEntitlement)
                window.parsliaNativePurchase = function() {
                    window.webkit.messageHandlers.parsliaPurchase.postMessage({});
                };

                // The iOS storefront must only show digital offers available through StoreKit.
                const blockedOffer = /(?:contact\\s+sales|enterprise\\s+plans?|business\\s+annual)/i;
                const removeWebOnlyOffers = function() {
                    document.querySelectorAll('a, button, [role="button"]').forEach(function(element) {
                        if (blockedOffer.test((element.textContent || '').trim())) {
                            element.hidden = true;
                            element.setAttribute('aria-hidden', 'true');
                        }
                    });
                };
                // At document start the root element may not exist yet.
                const observeOffers = function() {
                    removeWebOnlyOffers();
                    new MutationObserver(removeWebOnlyOffers).observe(document.documentElement, {
                        childList: true,
                        subtree: true
                    });
                };
                window.parsliaSetAccountToken = function(token) {
                    window.webkit.messageHandlers.parsliaPurchase.postMessage({accountToken: token});
                };
                if (document.readyState === 'loading') {
                    document.addEventListener('DOMContentLoaded', observeOffers, { once: true });
                } else {
                    observeOffers();
                }
            }
            """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        configuration.userContentController.addUserScript(purchaseBridge)
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.voiceInputScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        configuration.userContentController.add(context.coordinator, name: "parsliaPurchase")
        configuration.userContentController.add(context.coordinator, name: Self.microphoneHandlerName)
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onVoiceAccessNeedsSettings = onVoiceAccessNeedsSettings
        context.coordinator.update(
            entitlement: entitlement,
            hasAIImageBooster: hasAIImageBooster,
            signedTransactions: signedTransactions
        )
        context.coordinator.injectEntitlement(into: uiView)
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "parsliaPurchase")
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: microphoneHandlerName)
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
    }

    private static func entitlementJavaScript(
        entitlement: EntitlementTier,
        hasAIImageBooster: Bool,
        signedTransactions: [String]
    ) -> String? {
        let plan = switch entitlement {
        case .free: "free"
        case .starter: "starter"
        case .professional: "professional"
        case .business: "business"
        }
        let features = ParsliaFeature.allCases.filter { $0.isAvailable(with: entitlement) }.map(\.rawValue)
        let addOns = hasAIImageBooster ? ["aiImageBooster"] : []
        let data = try? JSONSerialization.data(withJSONObject: ["plan": plan, "features": features, "addOns": addOns, "signedTransactions": signedTransactions])
        guard let data, let json = String(data: data, encoding: .utf8) else { return nil }
        return "window.ParsliaNativeEntitlement=\(json);window.dispatchEvent(new CustomEvent('parslia-entitlement-changed',{detail:window.ParsliaNativeEntitlement}));"
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, ASWebAuthenticationPresentationContextProviding {
        private var authenticationSession: ASWebAuthenticationSession?
        private weak var authenticationWindow: UIWindow?
        private var entitlement: EntitlementTier
        private var hasAIImageBooster: Bool
        private var signedTransactions: [String]
        private let onAccountTokenChanged: (UUID?) -> Void
        private let onPurchaseRequested: () -> Void
        var onVoiceAccessNeedsSettings: (VoiceInputAccessMessage) -> Void
        private var voicePreparation: Task<Void, Never>?

        init(
            entitlement: EntitlementTier,
            hasAIImageBooster: Bool,
            signedTransactions: [String],
            onAccountTokenChanged: @escaping (UUID?) -> Void,
            onPurchaseRequested: @escaping () -> Void,
            onVoiceAccessNeedsSettings: @escaping (VoiceInputAccessMessage) -> Void
        ) {
            self.entitlement = entitlement
            self.hasAIImageBooster = hasAIImageBooster
            self.signedTransactions = signedTransactions
            self.onAccountTokenChanged = onAccountTokenChanged
            self.onPurchaseRequested = onPurchaseRequested
            self.onVoiceAccessNeedsSettings = onVoiceAccessNeedsSettings
        }

        func update(entitlement: EntitlementTier, hasAIImageBooster: Bool, signedTransactions: [String]) {
            self.entitlement = entitlement
            self.hasAIImageBooster = hasAIImageBooster
            self.signedTransactions = signedTransactions
        }

        func injectEntitlement(into webView: WKWebView) {
            guard webView.url?.host == ParsliaWebView.appHost else { return }
            guard let script = ParsliaWebView.entitlementJavaScript(
                entitlement: entitlement,
                hasAIImageBooster: hasAIImageBooster,
                signedTransactions: signedTransactions
            ) else { return }
            webView.evaluateJavaScript(script)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            injectEntitlement(into: webView)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard navigationAction.targetFrame?.isMainFrame == true,
                  let url = navigationAction.request.url,
                  url.scheme == "https",
                  url.host == "01krrzfrr3vvk2szh1vb8knxwh.hercules-auth.com",
                  URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(
                    URLQueryItem(name: "redirect_uri", value: "parslia://auth/callback")
                  ) == true else {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            guard authenticationSession == nil else { return }
            authenticationWindow = webView.window
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "parslia") { [weak self, weak webView] callback, _ in
                DispatchQueue.main.async {
                    self?.authenticationSession = nil
                    guard let webView else { return }
                    guard let callback,
                          let callbackURL = ParsliaWebView.authenticationCallbackURL(callback) else {
                        // Reset the web OIDC redirect-in-progress state after cancellation.
                        webView.reload()
                        return
                    }
                    // The web OIDC client retains its PKCE verifier and validates state.
                    webView.load(URLRequest(url: callbackURL))
                }
            }
            session.presentationContextProvider = self
            authenticationSession = session
            if !session.start() {
                authenticationSession = nil
                webView.reload()
            }
        }

        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            authenticationWindow ?? ASPresentationAnchor()
        }

        func webView(
            _ webView: WKWebView,
            requestMediaCapturePermissionFor origin: WKSecurityOrigin,
            initiatedByFrame _: WKFrameInfo,
            type: WKMediaCaptureType,
            decisionHandler: @escaping (WKPermissionDecision) -> Void
        ) {
            let kind: WebCaptureKind
            switch type {
            case .camera: kind = .camera
            case .microphone: kind = .microphone
            case .cameraAndMicrophone: kind = .cameraAndMicrophone
            @unknown default: kind = .cameraAndMicrophone
            }
            let choice = WebMediaCapturePolicy.choice(
                scheme: origin.`protocol`,
                host: origin.host,
                port: origin.port,
                kind: kind,
                record: VoicePermissionStatus.currentRecord(),
                appHost: ParsliaWebView.appHost
            )
            switch choice {
            case .grant:
                decisionHandler(.grant)
            case .deny:
                decisionHandler(.deny)
            case .showSettings(let message):
                decisionHandler(.deny)
                onVoiceAccessNeedsSettings(message)
            }
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.frameInfo.isMainFrame,
                  message.frameInfo.securityOrigin.protocol == "https",
                  message.frameInfo.securityOrigin.host == ParsliaWebView.appHost else { return }
            switch message.name {
            case "parsliaPurchase":
                if let body = message.body as? [String: Any], body.keys.contains("accountToken") {
                    onAccountTokenChanged((body["accountToken"] as? String).flatMap(UUID.init(uuidString:)))
                    return
                }
                onPurchaseRequested()
            case ParsliaWebView.microphoneHandlerName:
                guard let webView = message.webView else { return }
                let action = (message.body as? [String: Any])?["action"] as? String
                switch action {
                case "prepare":
                    prepareVoiceInput(in: webView)
                case "denied":
                    explainVoiceInputFailure()
                default:
                    break
                }
            default:
                break
            }
        }

        private func prepareVoiceInput(in webView: WKWebView) {
            guard voicePreparation == nil else { return }
            voicePreparation = Task { @MainActor in
                defer { voicePreparation = nil }
                let decision = await VoiceInputPreparation.prepare()
                guard webView.url?.host == ParsliaWebView.appHost else {
                    await finishVoiceInput(in: webView, granted: false)
                    return
                }
                switch decision {
                case .startListening:
                    await finishVoiceInput(in: webView, granted: true)
                case .showSettings(let message):
                    onVoiceAccessNeedsSettings(message)
                    await finishVoiceInput(in: webView, granted: false)
                case .request:
                    onVoiceAccessNeedsSettings(.voiceInputOff)
                    await finishVoiceInput(in: webView, granted: false)
                }
            }
        }

        private func finishVoiceInput(in webView: WKWebView, granted: Bool) async {
            let script = granted ? "window.parsliaMicrophoneReady(true)" : "window.parsliaMicrophoneReady(false)"
            _ = try? await webView.evaluateJavaScript(script)
        }

        private func explainVoiceInputFailure() {
            Task { @MainActor in
                let decision = VoiceInputAccess.decision(
                    record: VoicePermissionStatus.currentRecord(),
                    speech: VoicePermissionStatus.currentSpeech()
                )
                switch decision {
                case .showSettings(let message):
                    onVoiceAccessNeedsSettings(message)
                case .request:
                    let prepared = await VoiceInputPreparation.prepare()
                    if case .showSettings(let message) = prepared {
                        onVoiceAccessNeedsSettings(message)
                    }
                case .startListening:
                    onVoiceAccessNeedsSettings(.couldNotStart)
                }
            }
        }
    }
}

struct PaywallView: View {
    @EnvironmentObject private var store: SubscriptionStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                paywallContent
            }
            .navigationTitle("Subscriptions").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert("Parslia", isPresented: messageIsPresented) {
                Button("OK") { store.message = nil }
            } message: { Text(store.message ?? "") }
            .overlay { if store.isLoading { ProgressView().controlSize(.large) } }
            .task { if store.products.isEmpty { await store.loadProducts() } }
        }
    }

    private var paywallContent: some View {
        VStack(spacing: 18) {
            paywallHeader
            corePlans
            addOns
            accountActions
            legalLinks
        }
        .padding(22)
    }

    private var paywallHeader: some View {
        Group {
            ParsliaBrandMark(size: 76)
            Text("Choose your Parslia plan")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
            Text("Eligible new customers receive a 14-day free trial. After the trial, your selected plan renews automatically at the price and duration shown unless cancelled at least 24 hours before renewal.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    @ViewBuilder private var corePlans: some View {
        ForEach(store.coreProducts) { product in
            PlanCard(product: product, introEligible: store.isIntroEligible(product), isEnabled: store.accountToken != nil) {
                Task { await store.purchase(product) }
            }
        }
        if store.coreProducts.isEmpty && !store.isLoadingProducts {
            unavailableProductsMessage("Plans are currently unavailable from the App Store.")
        }
        if store.accountToken == nil {
            Text("Sign in as your workspace manager to subscribe.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var addOns: some View {
        Divider()
        Text("Add-ons")
            .font(.title2.bold())
            .frame(maxWidth: .infinity, alignment: .leading)
        Text("AI Image Booster adds 50 AI recipe images to an active paid plan each month.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        if !store.addOnProducts.isEmpty {
            ForEach(store.addOnProducts) { product in
                PlanCard(product: product, introEligible: false, isEnabled: store.tier != .free && store.accountToken != nil) {
                    Task { await store.purchase(product) }
                }
            }
            if store.tier == .free {
                Text("Choose a Parslia plan before adding the booster.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else if !store.isLoadingProducts {
            unavailableProductsMessage("AI Image Booster is currently unavailable from the App Store.")
        }
    }

    private func unavailableProductsMessage(_ text: String) -> some View {
        VStack(spacing: 10) {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Try Again") { Task { await store.loadProducts() } }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var accountActions: some View {
        VStack(spacing: 14) {
            Button("Restore Purchases") { Task { await store.restore() } }
            Link("Manage Subscription", destination: URL(string: "https://apps.apple.com/account/subscriptions")!)
        }
    }

    private var legalLinks: some View {
        VStack(spacing: 12) {
            HStack {
                Link("Privacy Policy", destination: URL(string: "https://parslia.app/privacy.html")!)
                Text("•")
                Link("Terms of Use", destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
            }
            .font(.footnote)
            Text("Payment is charged to your Apple Account at purchase, or after an eligible free trial. Cancellation takes effect at the end of the current billing period. Features remain available while Apple reports a verified active entitlement.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var messageIsPresented: Binding<Bool> {
        Binding(
            get: { store.message != nil },
            set: { if !$0 { store.message = nil } }
        )
    }
}

private struct PlanCard: View {
    let product: Product
    let introEligible: Bool
    var isEnabled = true
    let buy: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(product.displayName).font(.title3.bold())
            Text(product.description).foregroundStyle(.secondary)
            Text(introEligible
                 ? "14 days free, then \(product.displayPrice) per \(periodText). Auto-renews until cancelled."
                 : "\(product.displayPrice) per \(periodText). Auto-renews until cancelled.")
                .font(.subheadline)
            Button(introEligible ? "Start 14-Day Free Trial" : "Subscribe", action: buy)
                .buttonStyle(.borderedProminent).frame(maxWidth: .infinity).disabled(!isEnabled)
        }.padding().frame(maxWidth: .infinity, alignment: .leading)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
    private var periodText: String {
        guard let p = product.subscription?.subscriptionPeriod else { return "billing period" }
        return p.unit == .year ? "year" : "month"
    }
}
