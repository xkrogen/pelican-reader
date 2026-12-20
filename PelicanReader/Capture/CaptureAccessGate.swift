import WebKit

@MainActor
enum CaptureAccessGate: String {
    case signIn
    case subscription

    static func detect(in webView: WKWebView) async throws -> Self? {
        let result = try await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .defaultClient)
        return (result as? String).flatMap(Self.init(rawValue:))
    }

    private static let script = #"""
    const normalize = text => (text ?? "").replace(/\s+/g, " ").trim();
    const visible = element => {
        const bounds = element.getBoundingClientRect();
        if (!bounds.width || !bounds.height || bounds.right <= 0 || bounds.left >= innerWidth) return false;
        for (let ancestor = element; ancestor; ancestor = ancestor.parentElement) {
            const style = getComputedStyle(ancestor);
            if (ancestor.matches('[hidden], [aria-hidden="true"]') || style.visibility !== "visible" ||
                style.opacity === "0" || style.contentVisibility === "hidden") return false;
            if (style.position === "fixed") {
                const { top, bottom } = ancestor.getBoundingClientRect();
                if (bottom <= 0 || top >= innerHeight) return false;
            }
        }
        return true;
    };
    const signInAction = /^(?:sign in|log ?in|sign up|register|create (?:an? |your )?account)\b/i;
    const subscribeAction = /^(?:subscribe|start (?:an? |your )?(?:free )?trial|see (?:all )?plans|view (?:all )?plans|get unlimited access)\b/i;
    const signInRequired = [
        /^(?:please )?(?:(?:sign|log) in|register|create (?:an? |your )?account) to (?:continue|keep|finish) reading\b/i,
        /^(?:please )?(?:sign|log) in to read (?:this|the full) (?:article|story)\b/i,
        /^sign[- ]in required[.!]?$/i
    ];
    const subscriptionRequired = [
        /^(?:please )?subscribe (?:now )?to (?:continue|keep|finish) reading\b/i,
        /^to continue reading,? (?:please )?subscribe\b/i,
        /^(?:please )?subscribe to read (?:this|the full) (?:article|story)\b/i,
        /^(?:this|the full) (?:article|story) is (?:only )?(?:available )?for (?:paid )?subscribers\b/i,
        /^(?:subscribers[- ]only (?:article|story|content)|subscription required)[.!]?$/i,
        /^you(?:'ve|’ve| have) (?:reached|used) (?:your|all your) (?:free )?article(?:s| limit)\b/i
    ];
    const wallName = /(?:^|[\s_-])(?:paywall|regwall|registration[-_]wall|subscription[-_]wall|login[-_]wall|sign[-_]?in[-_]wall|article[-_]gate)(?:$|[\s_-])/i;
    const pageFurniture = "footer, nav, header, [role='banner'], [role='contentinfo'], [role='navigation']";

    const article = document.querySelector("article, [itemprop='articleBody']") ??
        document.querySelector("main, [role='main']") ?? document.body;
    const proseLength = Array.from(article?.querySelectorAll("p, blockquote") ?? []).reduce((total, paragraph) => {
        if (total >= 700 || paragraph.closest(pageFurniture) || !visible(paragraph)) return total;
        const text = normalize(paragraph.innerText);
        return total + (text.length >= 60 ? text.length : 0);
    }, 0);

    const modal = element => {
        if (element.matches("dialog[open], [aria-modal='true']")) return true;
        if (getComputedStyle(element).position !== "fixed") return false;
        const { width, height, top, bottom } = element.getBoundingClientRect();
        return width >= innerWidth * 0.65 && height >= innerHeight * 0.35 &&
            top <= innerHeight * 0.55 && bottom >= innerHeight * 0.45;
    };

    for (const signup of document.querySelectorAll('input[id="Regwall-signup"]')) {
        if (!visible(signup)) continue;
        for (let panel = signup.parentElement; panel && panel !== document.body; panel = panel.parentElement) {
            if (getComputedStyle(panel).position === "fixed" && panel.querySelector('a[href="#signin"]'))
                return "signIn";
        }
    }

    // Some registration walls put their controls in a cross-origin frame.
    for (const dialog of document.querySelectorAll("[role='dialog'][aria-modal='true'][aria-label]")) {
        const label = normalize(dialog.getAttribute("aria-label")).toLowerCase();
        const required = label === "continue reading" ||
            (dialog.id === "gateway-content" && label === "log in or create an account");
        if (!required || !visible(dialog)) continue;
        if (dialog.id === "gateway-content" && dialog.closest('[data-campaign*="PAYWALL"]') &&
            dialog.querySelector('[data-testid="onsite-messaging-unit-paymentOptionsV2"]')) return "subscription";
        for (const frame of dialog.querySelectorAll("iframe[src]")) {
            if (!visible(frame)) continue;
            try {
                const url = new URL(frame.src);
                if (url.origin !== location.origin && (url.protocol === "http:" || url.protocol === "https:") &&
                    url.pathname === "/auth/iframe/enter-email") return "signIn";
            } catch {}
        }
    }

    // A required-access message must be paired with an action in its own region.
    // Article prose and optional offers elsewhere on the page provide no evidence.
    for (const action of document.querySelectorAll("button, a[href], [role='button'], input[type='submit']")) {
        const label = normalize(action.getAttribute("aria-label") || action.innerText || action.value);
        const isSignIn = signInAction.test(label);
        if ((!isSignIn && !subscribeAction.test(label)) || !visible(action)) continue;

        const inPageFurniture = action.closest(pageFurniture) !== null;
        const form = action.closest("form");
        const hasPassword = isSignIn && form &&
            Array.from(form.querySelectorAll("input[type='password']")).some(visible);
        for (let scope = action.parentElement; scope && scope !== document.body; scope = scope.parentElement) {
            const name = [scope.id, scope.getAttribute("class"), scope.getAttribute("data-testid")]
                .join(" ").replace(/([a-z])([A-Z])/g, "$1-$2");
            const blockingRegion = modal(scope) || wallName.test(name);
            if (inPageFurniture && !blockingRegion) continue;

            const text = scope.innerText ?? "";
            if (text.length > 1500) break;
            if (blockingRegion || proseLength < 700) {
                const lines = text.split("\n").map(normalize);
                if (lines.some(line => subscriptionRequired.some(pattern => pattern.test(line)))) return "subscription";
                if (lines.some(line => signInRequired.some(pattern => pattern.test(line)))) return "signIn";
                if (hasPassword && (scope === form || blockingRegion)) return "signIn";
            }
        }
    }
    return null;
    """#
}
