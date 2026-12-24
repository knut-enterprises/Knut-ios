import UIKit
import Capacitor
import SafariServices
import StoreKit
import WebKit

/// The app's one screen: VIBA in a web view, plus the two things the web can't do on an iPhone.
class VibaViewController: CAPBridgeViewController {
    override func capacitorDidLoad() {
        bridge?.registerPluginInstance(VibaStorePlugin())
        bridge?.registerPluginInstance(VibaLinksPlugin())
        // Swiping from the edge goes back, so no page is a dead end.
        webView?.allowsBackForwardNavigationGestures = true
    }
}

/// Keeps people inside the app. Without this, a link that asks for a new window opens the phone's browser.
@objc(VibaLinksPlugin)
class VibaLinksPlugin: CAPPlugin, CAPBridgedPlugin {
    let identifier = "VibaLinksPlugin"
    let jsName = "VibaLinks"
    let pluginMethods: [CAPPluginMethod] = []

    private static let ownHosts = ["vibaguru.duckdns.org", "2-29-174-220.sslip.io"]

    /// VIBA itself, and Apple's sign-in pages, which must hand the person back to VIBA.
    private func staysInView(_ host: String) -> Bool {
        VibaLinksPlugin.ownHosts.contains(host) || host == "apple.com" || host.hasSuffix(".apple.com")
    }

    override func shouldOverrideLoad(_ navigationAction: WKNavigationAction) -> NSNumber? {
        guard let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased() else { return nil }
        let newWindow = navigationAction.targetFrame == nil
        guard newWindow || navigationAction.targetFrame?.isMainFrame == true else { return nil }

        if staysInView(host) {
            if !newWindow { return NSNumber(value: false) }
            let request = navigationAction.request
            DispatchQueue.main.async { [weak self] in self?.webView?.load(request) }
            return NSNumber(value: true)
        }
        // Any other site opens in a browser sheet over the app, with a Done button.
        DispatchQueue.main.async { [weak self] in
            guard let top = self?.bridge?.viewController, top.presentedViewController == nil else { return }
            top.present(SFSafariViewController(url: url), animated: true)
        }
        return NSNumber(value: true)
    }
}

/// Member and Pro, bought through Apple. The page shows the plans; VIBA's server checks Apple's
/// signature on every purchase before it gives anything.
@objc(VibaStorePlugin)
class VibaStorePlugin: CAPPlugin, CAPBridgedPlugin {
    let identifier = "VibaStorePlugin"
    let jsName = "VibaStore"
    let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "products", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "purchase", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "finish", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "current", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "restore", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "manage", returnType: CAPPluginReturnPromise)
    ]
    private var updates: Task<Void, Never>?

    override func load() {
        // Renewals, approvals and purchases made elsewhere arrive here at any time.
        updates = Task { [weak self] in
            for await _ in Transaction.updates {
                await MainActor.run { self?.bridge?.triggerWindowJSEvent(eventName: "viba-store-changed") }
            }
        }
    }

    deinit { updates?.cancel() }

    @objc func products(_ call: CAPPluginCall) {
        let ids = (call.getArray("ids") ?? []).compactMap { $0 as? String }
        Task {
            do {
                var list: [[String: Any]] = []
                for product in try await Product.products(for: ids) {
                    var trialDays = 0
                    if let subscription = product.subscription, let offer = subscription.introductoryOffer,
                       offer.paymentMode == .freeTrial, await subscription.isEligibleForIntroOffer {
                        trialDays = VibaStorePlugin.days(offer.period) * offer.periodCount
                    }
                    list.append(["id": product.id, "price": product.displayPrice, "trialDays": trialDays])
                }
                call.resolve(["products": list])
            } catch { call.reject("store_unavailable") }
        }
    }

    @objc func purchase(_ call: CAPPluginCall) {
        guard let id = call.getString("id"), let token = UUID(uuidString: call.getString("appAccountToken") ?? "") else {
            call.reject("invalid_request")
            return
        }
        Task { @MainActor in
            do {
                guard let product = try await Product.products(for: [id]).first else {
                    self.explain("the plan isn't available right now")
                    call.reject("product_unavailable")
                    return
                }
                let options: Set<Product.PurchaseOption> = [.appAccountToken(token)]
                let outcome: Product.PurchaseResult
                // Apple's payment sheet needs to know which window to appear in.
                if #available(iOS 17.0, *), let scene = self.bridge?.viewController?.view.window?.windowScene {
                    outcome = try await product.purchase(confirmIn: scene, options: options)
                } else {
                    outcome = try await product.purchase(options: options)
                }
                switch outcome {
                case .success(let result):
                    call.resolve(["state": "purchased", "id": String(result.unsafePayloadValue.id), "signed": result.jwsRepresentation])
                case .pending:
                    call.resolve(["state": "pending"])
                case .userCancelled:
                    call.resolve(["state": "cancelled"])
                @unknown default:
                    call.resolve(["state": "cancelled"])
                }
            } catch {
                self.explain(VibaStorePlugin.reason(error))
                call.reject("purchase_failed")
            }
        }
    }

    /// Says plainly why Apple didn't open its payment sheet, instead of leaving people to guess.
    @MainActor private func explain(_ reason: String) {
        guard let top = bridge?.viewController, top.presentedViewController == nil else { return }
        let alert = UIAlertController(title: "Apple couldn't start the purchase", message: "You haven't been charged. Reason: \(reason).", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        top.present(alert, animated: true)
    }

    private static func reason(_ error: Error) -> String {
        let detail = error as NSError
        var text = "\(error.localizedDescription) (\(String(describing: error)), \(detail.domain) \(detail.code))"
        if let cause = detail.userInfo[NSUnderlyingErrorKey] as? NSError { text += " \(cause.domain) \(cause.code)" }
        return String(text.prefix(400))
    }

    /// Called once VIBA has saved the purchase. Until then Apple keeps offering it, so nothing paid for is lost.
    @objc func finish(_ call: CAPPluginCall) {
        let id = call.getString("id") ?? ""
        Task {
            for await result in Transaction.unfinished where String(result.unsafePayloadValue.id) == id {
                await result.unsafePayloadValue.finish()
            }
            call.resolve()
        }
    }

    @objc func current(_ call: CAPPluginCall) {
        Task { call.resolve(["transactions": await VibaStorePlugin.owned()]) }
    }

    @objc func restore(_ call: CAPPluginCall) {
        Task {
            do {
                try await AppStore.sync()
                call.resolve(["transactions": await VibaStorePlugin.owned()])
            } catch { call.reject("restore_failed") }
        }
    }

    @objc func manage(_ call: CAPPluginCall) {
        Task { @MainActor in
            guard let scene = self.bridge?.viewController?.view.window?.windowScene else { call.reject("no_window"); return }
            do {
                try await AppStore.showManageSubscriptions(in: scene)
                call.resolve()
            } catch { call.reject("manage_failed") }
        }
    }

    /// Everything this Apple ID holds now, plus purchases VIBA hasn't saved yet.
    private static func owned() async -> [[String: Any]] {
        var seen: Set<UInt64> = []
        var list: [[String: Any]] = []
        func add(_ result: VerificationResult<Transaction>) {
            let id = result.unsafePayloadValue.id
            if seen.insert(id).inserted { list.append(["id": String(id), "signed": result.jwsRepresentation]) }
        }
        for await result in Transaction.currentEntitlements { add(result) }
        for await result in Transaction.unfinished { add(result) }
        return list
    }

    private static func days(_ period: Product.SubscriptionPeriod) -> Int {
        switch period.unit {
        case .day: return period.value
        case .week: return period.value * 7
        case .month: return period.value * 30
        case .year: return period.value * 365
        @unknown default: return 0
        }
    }
}
