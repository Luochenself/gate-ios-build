import SwiftUI
import WebKit

/// 在 App 内嵌 Vela 单图（本地单文件 HTML，内置 Gate 数据源与精简指标）。
struct VelaChartView: UIViewRepresentable {
    let contract: String
    let timeframe: String
    var livePrice: Double = 0
    var quoteTime: TimeInterval = 0
    var positionLevels: [ChartPositionLevel] = []
    var isDark: Bool = false
    var reloadToken: Int = 0
    var onReady: () -> Void = {}
    var onDataState: (String) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }

    private static let darkBackground = UIColor(red: 15.0 / 255.0, green: 19.0 / 255.0, blue: 24.0 / 255.0, alpha: 1.0)

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let controller = WKUserContentController()
        controller.add(context.coordinator, name: "gateChart")

        let config = WKWebViewConfiguration()
        config.userContentController = controller
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        // 关闭 WKWebView 自带的文字选择交互，防止 iOS 长按十字线时弹出系统文字放大镜挡住图表。
        config.preferences.isTextInteractionEnabled = false

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        let bg = isDark ? Self.darkBackground : UIColor.white
        webView.backgroundColor = bg
        webView.scrollView.backgroundColor = bg
        webView.allowsLinkPreview = false
        webView.scrollView.bounces = false
        webView.scrollView.alwaysBounceVertical = false
        webView.scrollView.alwaysBounceHorizontal = false
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never

        context.coordinator.load(in: webView, contract: contract, timeframe: timeframe, isDark: isDark)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        let bg = isDark ? Self.darkBackground : UIColor.white
        webView.backgroundColor = bg
        webView.scrollView.backgroundColor = bg
        context.coordinator.sync(
            webView,
            contract: contract,
            timeframe: timeframe,
            livePrice: livePrice,
            positionLevels: positionLevels,
            isDark: isDark
        )
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "gateChart")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var parent: VelaChartView
        private var loaded = false
        private var currentContract: String?
        private var currentTimeframe: String?
        private var currentDark: Bool?
        private var lastSentQuoteTime: TimeInterval = 0
        private var lastSentPositionLevels: [ChartPositionLevel] = []
        private var lastReloadToken = 0

        init(_ parent: VelaChartView) {
            self.parent = parent
        }

        func load(in webView: WKWebView, contract: String, timeframe: String, isDark: Bool) {
            guard let url = Bundle.main.url(forResource: "chart", withExtension: "html", subdirectory: "ChartWeb")
                ?? Bundle.main.url(forResource: "chart", withExtension: "html")
            else {
                parent.onError("找不到本地图表资源 chart.html")
                return
            }
            loaded = false
            lastSentQuoteTime = 0
            lastSentPositionLevels = []
            let safeContract = Self.sanitize(contract)
            let safeTimeframe = Self.sanitize(timeframe)
            currentContract = safeContract
            currentTimeframe = safeTimeframe
            currentDark = isDark
            let inject = "window.__GATE_INITIAL_SYMBOL__='\(safeContract)';window.__GATE_INITIAL_TIMEFRAME__='\(safeTimeframe)';window.__GATE_INITIAL_DARK__=\(isDark);"
            let controller = webView.configuration.userContentController
            controller.removeAllUserScripts()
            controller.addUserScript(WKUserScript(source: inject, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            webView.loadFileURL(url, allowingReadAccessTo: url)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            load(in: webView, contract: parent.contract, timeframe: parent.timeframe, isDark: parent.isDark)
        }

        func sync(_ webView: WKWebView, contract: String, timeframe: String, livePrice: Double, positionLevels: [ChartPositionLevel], isDark: Bool) {
            if parent.reloadToken != lastReloadToken {
                lastReloadToken = parent.reloadToken
                load(in: webView, contract: contract, timeframe: timeframe, isDark: isDark)
                return
            }
            guard loaded else { return }
            if currentDark != isDark {
                currentDark = isDark
                let mode = isDark ? "dark" : "light"
                webView.evaluateJavaScript("window.gateChart && window.gateChart.setColorScheme('\(mode)');", completionHandler: nil)
            }
            var marketChanged = false
            let safeContract = Self.sanitize(contract)
            if currentContract != safeContract {
                currentContract = safeContract
                lastSentQuoteTime = 0
                marketChanged = true
                webView.evaluateJavaScript("window.gateChart && window.gateChart.setSymbol('\(safeContract)');", completionHandler: nil)
            }
            let safeTimeframe = Self.sanitize(timeframe)
            if currentTimeframe != safeTimeframe {
                currentTimeframe = safeTimeframe
                lastSentQuoteTime = 0
                marketChanged = true
                webView.evaluateJavaScript("window.gateChart && window.gateChart.setTimeframe('\(safeTimeframe)');", completionHandler: nil)
            }
            // 把顶部行情同一个 WebSocket 的最新价推入图表，驱动正在形成的 K 线和最新价标记，
            // 避免图表只靠 1 秒 REST 轮询导致比顶部慢半拍。
            if livePrice > 0, parent.quoteTime != lastSentQuoteTime {
                lastSentQuoteTime = parent.quoteTime
                let millis = Int64(parent.quoteTime * 1000)
                webView.evaluateJavaScript("window.gateChart?.setLivePrice(\(livePrice), '\(safeContract)', \(millis));", completionHandler: nil)
            }
            // 把当前合约的开仓 / 止盈 / 止损 / 强平价推给图表画水平线。
            if marketChanged || positionLevels != lastSentPositionLevels {
                lastSentPositionLevels = positionLevels
                if let data = try? JSONEncoder().encode(positionLevels),
                   let json = String(data: data, encoding: .utf8) {
                    webView.evaluateJavaScript("window.gateChart && window.gateChart.setPositionLevels(\(json));", completionHandler: nil)
                }
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "gateChart", let body = message.body as? [String: Any] else { return }
            let type = (body["type"] as? String) ?? ""
            switch type {
            case "ready":
                loaded = true
                if let contract = body["contract"] as? String {
                    currentContract = Self.sanitize(contract)
                }
                if let timeframe = body["timeframe"] as? String {
                    currentTimeframe = Self.sanitize(timeframe)
                }
                parent.onReady()
                if let webView = message.webView {
                    sync(
                        webView,
                        contract: parent.contract,
                        timeframe: parent.timeframe,
                        livePrice: parent.livePrice,
                        positionLevels: parent.positionLevels,
                        isDark: parent.isDark
                    )
                }
            case "market":
                if let contract = body["contract"] as? String {
                    currentContract = Self.sanitize(contract)
                }
                if let timeframe = body["timeframe"] as? String {
                    currentTimeframe = Self.sanitize(timeframe)
                }
            case "data":
                if let state = body["state"] as? String, !state.isEmpty {
                    parent.onDataState(state)
                }
            case "error":
                parent.onError((body["message"] as? String) ?? "图表脚本错误")
            default:
                break
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // 兜底：关闭 WKWebView 内部的系统长按手势，避免 iOS 文字放大镜抢占图表的长按十字线。
            DispatchQueue.main.async {
                Self.disableSystemLongPress(in: webView)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak webView] in
                guard let webView else { return }
                Self.disableSystemLongPress(in: webView)
            }
        }

        private static func disableSystemLongPress(in view: UIView) {
            for recognizer in view.gestureRecognizers ?? [] {
                if recognizer is UILongPressGestureRecognizer {
                    recognizer.isEnabled = false
                }
            }
            for subview in view.subviews {
                disableSystemLongPress(in: subview)
            }
        }

        private static func sanitize(_ text: String) -> String {
            let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_")
            return String(text.uppercased().filter { allowed.contains($0) })
        }
    }
}

/// 图表卡片：顶部是合约/周期切换与持仓入口，下面是 Vela 单图。
struct VelaChartCard: View {
    @EnvironmentObject private var session: TradingSession
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }

    var chartHeight: CGFloat = 460

    @State private var timeframe = "60"
    @State private var ready = false
    @State private var dataState = "loading"
    @State private var reloadToken = 0
    @State private var errorText: String?

    private struct TimeframeOption: Identifiable {
        let id: String
        let title: String
    }

    private let timeframeOptions: [TimeframeOption] = [
        TimeframeOption(id: "3", title: "3m"),
        TimeframeOption(id: "15", title: "15m"),
        TimeframeOption(id: "60", title: "1h"),
        TimeframeOption(id: "240", title: "4h"),
        TimeframeOption(id: "D", title: "1D"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("行情图")
                    .font(.caption.weight(.bold))
                    .tracking(0.6)
                    .foregroundStyle(AppTheme.textSecondary)
                contractMenu
                Spacer(minLength: 4)
            }

            HStack(spacing: 6) {
                ForEach(timeframeOptions, id: \.id) { option in
                    let active = timeframe == option.id
                    Button {
                        timeframe = option.id
                    } label: {
                        Text(option.title)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(active ? Color.white : AppTheme.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(active ? AppTheme.accentTint : AppTheme.fieldBg)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(active ? Color.clear : AppTheme.fieldBorder.opacity(0.75), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isDark ? Color(red: 15.0 / 255.0, green: 19.0 / 255.0, blue: 24.0 / 255.0) : Color.white)

                VelaChartView(
                    contract: session.selectedContract.rawValue,
                    timeframe: timeframe,
                    livePrice: session.prices.price(for: session.selectedContract.rawValue),
                    quoteTime: session.prices.timestamp(for: session.selectedContract.rawValue),
                    positionLevels: chartPositionLevels,
                    isDark: isDark,
                    reloadToken: reloadToken,
                    onReady: {
                        ready = true
                        errorText = nil
                    },
                    onDataState: { state in
                        dataState = state
                        if state == "loaded" { errorText = nil }
                    },
                    onError: { message in
                        errorText = message
                    }
                )
                .frame(height: chartHeight)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                if !ready || dataState == "loading" {
                    VStack(spacing: 8) {
                        ProgressView()
                            .tint(isDark ? Color.white.opacity(0.8) : AppTheme.textSecondary)
                        Text(ready ? "K线加载中…" : "图表加载中…")
                            .font(.caption)
                            .foregroundStyle(isDark ? Color.white.opacity(0.72) : AppTheme.textSecondary)
                    }
                    .allowsHitTesting(false)
                } else if dataState == "empty" {
                    VStack(spacing: 6) {
                        Text("K线加载较慢，正在自动重试…")
                            .font(.caption)
                            .foregroundStyle(isDark ? Color.white.opacity(0.72) : AppTheme.textSecondary)
                        Button {
                            dataState = "loading"
                            reloadToken += 1
                        } label: {
                            Text("重新加载")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(AppTheme.accentTint)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(height: chartHeight)
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(isDark ? Color(red: 42.0 / 255.0, green: 50.0 / 255.0, blue: 61.0 / 255.0) : AppTheme.fieldBorder.opacity(0.8), lineWidth: 1)
            )

            if let errorText = errorText {
                Text(errorText)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.dangerTint)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(AppTheme.card)
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(AppTheme.fieldBorder.opacity(0.42), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.055), radius: 12, y: 4)
        )
    }

    private var chartPositionLevels: [ChartPositionLevel] {
        let contract = session.selectedContract.rawValue
        var levels: [ChartPositionLevel] = []
        var seen = Set<String>()
        func appendLevel(_ kind: String, _ price: Double, _ label: String) {
            guard price.isFinite, price > 0 else { return }
            let key = "\(kind)|\(String(format: "%.6f", price))"
            guard !seen.contains(key) else { return }
            seen.insert(key)
            levels.append(ChartPositionLevel(kind: kind, price: price, label: label))
        }
        for pos in session.monitor.positions where pos.contract == contract && pos.absSize > 0 {
            appendLevel("entry", pos.entryPrice, pos.direction == .long ? "开多" : "开空")
            appendLevel("liquidation", pos.liqPrice, "强平")
            let orders = session.monitor.priceOrders.filter { $0.matches(pos) && $0.triggerPrice > 0 }
            let tps = orders.filter { $0.kind(for: pos) == .takeProfit }
            for (idx, order) in tps.enumerated() {
                appendLevel("takeProfit", order.triggerPrice, tps.count > 1 ? "止盈\(idx + 1)" : "止盈")
            }
            let sls = orders.filter { $0.kind(for: pos) == .stopLoss }
            for (idx, order) in sls.enumerated() {
                appendLevel("stopLoss", order.triggerPrice, sls.count > 1 ? "止损\(idx + 1)" : "止损")
            }
        }
        return levels
    }

    private var contractMenu: some View {
        Menu {
            ForEach(SupportedContract.allCases) { c in
                Button {
                    session.selectedContract = c
                } label: {
                    if session.selectedContract == c {
                        Label(c.displayName, systemImage: "checkmark")
                    } else {
                        Text(c.displayName)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(session.selectedContract.displayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AppTheme.textSecondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(AppTheme.fieldBg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(AppTheme.fieldBorder.opacity(0.8), lineWidth: 1)
                    )
            )
        }
    }
}