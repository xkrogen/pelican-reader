import WebKit

enum OfflineSVGAnimation {
    @MainActor
    static func install(in controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(
            source: script,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: .defaultClient
        ))
    }

    // Reconnect a declarative diagram to its labelled control without running
    // publisher code. The existing replay rules still block remote resources.
    private static let script = """
    for (const button of document.querySelectorAll("button[aria-controls]")) {
        const label = button.getAttribute("aria-label");
        if (label !== "Play animation" && label !== "Pause animation") continue;
        const panel = document.getElementById(button.getAttribute("aria-controls"));
        if (!panel) continue;
        const candidates = panel instanceof SVGSVGElement ? [panel] : panel.querySelectorAll("svg");
        const animated = Array.from(candidates).filter(svg =>
            typeof svg.pauseAnimations === "function" &&
            svg.querySelector("animateMotion, animateTransform, animate"));
        if (!animated.length) continue;
        function setPlaying(playing) {
            for (const svg of animated) {
                if (playing) svg.unpauseAnimations();
                else svg.pauseAnimations();
            }
            const action = playing ? "Pause animation" : "Play animation";
            button.setAttribute("aria-label", action);
            button.setAttribute("title", action);
            button.textContent = playing ? "⏸" : "▶";
        }

        setPlaying(false);
        button.addEventListener("click", event => {
            event.preventDefault();
            setPlaying(animated.every(svg => svg.animationsPaused()));
        });
    }
    """
}
