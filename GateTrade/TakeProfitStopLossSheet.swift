import SwiftUI
import Foundation

/// 给单个持仓设置或修改 Gate 服务端托管的止盈 / 止损条件单。
struct TakeProfitStopLossSheet: View {
    @EnvironmentObject private var session: TradingSession
    @Environment(\.dismiss) private var dismiss

    let position: PositionSnapshot

    @State private var takeProfitPriceText = ""
    @State private var takeProfitPercentText = ""
    @State private var stopLossPriceText = ""
    @State private var stopLossPercentText = ""
    @State private var errorText: String?
    @State private var submitting = false
    @State private var isSyncing = false
    @State private var didPrefill = false
    @State private var contractMultiplier: Double = 0

    private var livePosition: PositionSnapshot {
        session.monitor.positions.first {
            $0.contract == position.contract && $0.mode == position.mode
        } ?? position
    }

    private var referencePrice: Double {
        livePosition.markPrice > 0 ? livePosition.markPrice : livePosition.entryPrice
    }

    private var directionColor: Color {
        livePosition.direction == .long ? AppTheme.longTint : AppTheme.shortTint
    }

    private var isLong: Bool { livePosition.direction == .long }

    private var matchingOrders: [PriceOrderSnapshot] {
        session.monitor.priceOrdersMatching(livePosition)
    }

    private var existingTakeProfit: PriceOrderSnapshot? {
        matchingOrders.first { $0.kind(for: livePosition) == .takeProfit }
    }

    private var existingStopLoss: PriceOrderSnapshot? {
        matchingOrders.first { $0.kind(for: livePosition) == .stopLoss }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    positionSummary
                    inputCard
                    if let errorText = errorText {
                        Text(errorText)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(AppTheme.dangerTint)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(AppTheme.dangerTint.opacity(0.08))
                            )
                    }
                    submitButton
                }
                .padding(16)
            }
            .background(
                LinearGradient(colors: [AppTheme.bgTop, AppTheme.bgBottom], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            )
            .navigationTitle(existingTakeProfit != nil || existingStopLoss != nil ? "修改止盈 / 止损" : "止盈 / 止损")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(submitting)
                }
            }
            .onAppear {
                prefillFromExistingIfNeeded()
            }
            .task(id: livePosition.contract) {
                contractMultiplier = await session.contractMultiplier(for: livePosition.contract)
            }
        }
    }

    private var positionSummary: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(livePosition.contract.replacingOccurrences(of: "_USDT", with: ""))
                    .font(.headline.weight(.bold))
                    .foregroundStyle(AppTheme.textPrimary)
                Text(livePosition.direction.label)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(directionColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(directionColor.opacity(0.12)))
                Spacer()
                Text("\(livePosition.absSize) 张 · \(Formatters.money(livePosition.leverage, digits: 0))x")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(AppTheme.textSecondary)
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                metric("开仓价", Formatters.price(livePosition.entryPrice))
                metric("当前标记价", referencePrice > 0 ? Formatters.price(referencePrice) : "--")
                metric("当前止盈", existingTakeProfit.map { String(format: "%.2f", $0.triggerPrice) } ?? "--")
                metric("当前止损", existingStopLoss.map { String(format: "%.2f", $0.triggerPrice) } ?? "--")
            }
        }
        .padding(14)
        .background(cardBackground)
    }

    private var inputCard: some View {
        VStack(spacing: 12) {
            sideEditor(
                title: "止盈",
                tint: AppTheme.successTint,
                isTakeProfit: true,
                priceText: $takeProfitPriceText,
                percentText: $takeProfitPercentText,
                existing: existingTakeProfit
            )
            Divider()
                .background(AppTheme.fieldBorder.opacity(0.7))
            sideEditor(
                title: "止损",
                tint: AppTheme.dangerTint,
                isTakeProfit: false,
                priceText: $stopLossPriceText,
                percentText: $stopLossPercentText,
                existing: existingStopLoss
            )
        }
        .padding(14)
        .background(cardBackground)
    }

    private func sideEditor(
        title: String,
        tint: Color,
        isTakeProfit: Bool,
        priceText: Binding<String>,
        percentText: Binding<String>,
        existing: PriceOrderSnapshot?
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Label(title, systemImage: isTakeProfit ? "target" : "shield.lefthalf.filled")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(tint)
                if let existing {
                    Text("已有 \(String(format: "%.2f", existing.triggerPrice))")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(tint.opacity(0.12)))
                }
                Spacer()
            }

            HStack(spacing: 8) {
                linkedField(
                    label: "价格 (USDT)",
                    placeholder: "输入价格",
                    text: priceText
                )
                .onChange(of: priceText.wrappedValue) { newValue in
                    priceChanged(isTakeProfit: isTakeProfit, text: newValue)
                }

                linkedField(
                    label: "收益率 (%)",
                    placeholder: isTakeProfit ? "+10.00" : "-5.00",
                    text: percentText
                )
                .onChange(of: percentText.wrappedValue) { newValue in
                    percentChanged(isTakeProfit: isTakeProfit, text: newValue)
                }
            }

            HStack(spacing: 8) {
                Text("0%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(AppTheme.textSecondary)
                PercentSlider(value: percentBinding(isTakeProfit: isTakeProfit), tint: tint)
                Text("100%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(AppTheme.textSecondary)
            }

            HStack(spacing: 6) {
                Text(isTakeProfit ? "预计盈利" : "预计亏损")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.textSecondary)
                Spacer(minLength: 4)
                Text(estimatedPnlText(isTakeProfit: isTakeProfit))
                    .font(.subheadline.monospacedDigit().weight(.bold))
                    .foregroundStyle(tint)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tint.opacity(0.08))
            )
        }
    }

    private func linkedField(label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            TextField(placeholder, text: text)
                .keyboardType(.numbersAndPunctuation)
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(AppTheme.fieldBg)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(AppTheme.fieldBorder.opacity(0.8), lineWidth: 1)
                        )
                )
                .disabled(submitting)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var submitTitle: String {
        existingTakeProfit != nil || existingStopLoss != nil ? "保存修改" : "挂止盈 / 止损单"
    }

    private var submitButton: some View {
        Button {
            Task { await submit() }
        } label: {
            HStack(spacing: 8) {
                if submitting {
                    ProgressView()
                        .tint(.white)
                }
                Text(submitting ? "提交中…" : submitTitle)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(AppTheme.accentTint)
            )
        }
        .disabled(submitting || session.executor.busy)
        .opacity((submitting || session.executor.busy) ? 0.55 : 1)
    }

    private func metric(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.caption2)
                .foregroundStyle(AppTheme.textSecondary)
            Spacer(minLength: 4)
            Text(value)
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
                .lineLimit(1)
        }
    }

    private var cardBackground: some View {
        TradePanel()
    }

    private func parsePrice(_ text: String) -> Double? {
        let cleaned = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
        guard !cleaned.isEmpty else { return nil }
        return Double(cleaned)
    }

    private func parsePercent(_ text: String) -> Double? {
        let cleaned = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "%", with: "")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "+", with: "")
        guard !cleaned.isEmpty else { return nil }
        return Double(cleaned)
    }

    private func prefillFromExistingIfNeeded() {
        guard !didPrefill else { return }
        didPrefill = true
        let entry = livePosition.entryPrice
        let leverage = livePosition.leverage

        if let tp = existingTakeProfit {
            takeProfitPriceText = Formatters.price(tp.triggerPrice)
            if let roi = ROIHelper.signedROI(entry: entry, target: tp.triggerPrice, leverage: leverage, isLong: isLong) {
                takeProfitPercentText = String(format: "%+.2f", abs(roi))
            }
        }
        if let sl = existingStopLoss {
            stopLossPriceText = Formatters.price(sl.triggerPrice)
            if let roi = ROIHelper.signedROI(entry: entry, target: sl.triggerPrice, leverage: leverage, isLong: isLong) {
                stopLossPercentText = String(format: "%+.2f", -abs(roi))
            }
        }
    }

    private func priceChanged(isTakeProfit: Bool, text: String) {
        guard !isSyncing else { return }
        guard let price = parsePrice(text), price > 0 else {
            setPercentText(isTakeProfit: isTakeProfit, value: "")
            return
        }
        guard let roi = ROIHelper.signedROI(
            entry: livePosition.entryPrice,
            target: price,
            leverage: livePosition.leverage,
            isLong: isLong
        ) else { return }
        let formatted = String(format: "%+.2f", isTakeProfit ? abs(roi) : -abs(roi))
        setPercentText(isTakeProfit: isTakeProfit, value: formatted)
    }

    private func percentChanged(isTakeProfit: Bool, text: String) {
        guard !isSyncing else { return }
        guard let pct = parsePercent(text) else {
            setPriceText(isTakeProfit: isTakeProfit, value: "")
            return
        }
        guard let price = ROIHelper.targetPrice(
            entry: livePosition.entryPrice,
            leverage: livePosition.leverage,
            percent: isTakeProfit ? abs(pct) : -abs(pct),
            isLong: isLong,
            isTakeProfit: isTakeProfit
        ) else {
            setPriceText(isTakeProfit: isTakeProfit, value: "")
            return
        }
        setPriceText(isTakeProfit: isTakeProfit, value: Formatters.price(price))
    }

    private func setPercentText(isTakeProfit: Bool, value: String) {
        if isTakeProfit {
            if takeProfitPercentText != value {
                isSyncing = true
                takeProfitPercentText = value
                DispatchQueue.main.async { self.isSyncing = false }
            }
        } else {
            if stopLossPercentText != value {
                isSyncing = true
                stopLossPercentText = value
                DispatchQueue.main.async { self.isSyncing = false }
            }
        }
    }

    private func setPriceText(isTakeProfit: Bool, value: String) {
        if isTakeProfit {
            if takeProfitPriceText != value {
                isSyncing = true
                takeProfitPriceText = value
                DispatchQueue.main.async { self.isSyncing = false }
            }
        } else {
            if stopLossPriceText != value {
                isSyncing = true
                stopLossPriceText = value
                DispatchQueue.main.async { self.isSyncing = false }
            }
        }
    }

    private func percentBinding(isTakeProfit: Bool) -> Binding<Double> {
        Binding(
            get: { percentSliderValue(isTakeProfit: isTakeProfit) },
            set: { newValue in
                sliderChanged(isTakeProfit: isTakeProfit, value: newValue)
            }
        )
    }

    private func percentSliderValue(isTakeProfit: Bool) -> Double {
        let text = isTakeProfit ? takeProfitPercentText : stopLossPercentText
        guard let pct = parsePercent(text) else { return 0 }
        return min(max(abs(pct), 0), 100)
    }

    private func sliderChanged(isTakeProfit: Bool, value: Double) {
        let clamped = min(max(value, 0), 100)
        let signed = isTakeProfit ? clamped : -clamped
        guard let target = ROIHelper.targetPrice(
            entry: livePosition.entryPrice,
            leverage: livePosition.leverage,
            percent: signed,
            isLong: isLong,
            isTakeProfit: isTakeProfit
        ) else { return }
        setPercentText(isTakeProfit: isTakeProfit, value: String(format: "%+.2f", signed))
        setPriceText(isTakeProfit: isTakeProfit, value: Formatters.price(target))
    }

    private func estimatedPnl(isTakeProfit: Bool) -> Double? {
        let text = isTakeProfit ? takeProfitPriceText : stopLossPriceText
        guard let target = parsePrice(text), target > 0 else { return nil }
        let entry = livePosition.entryPrice
        let contracts = Double(livePosition.absSize)
        guard entry > 0, contracts > 0 else { return nil }
        let priceDelta = isLong ? (target - entry) : (entry - target)
        if contractMultiplier > 0 {
            return priceDelta * contracts * contractMultiplier
        }
        // 乘数未返回时先用「保证金 × 杠杆」估算名义价值，避免界面先显示 "--"。
        let notional = livePosition.margin * livePosition.leverage
        guard notional > 0 else { return nil }
        return priceDelta / entry * notional
    }

    private func estimatedPnlText(isTakeProfit: Bool) -> String {
        guard let pnl = estimatedPnl(isTakeProfit: isTakeProfit) else { return "-- U" }
        if abs(pnl) < 0.005 { return "0.00 U" }
        return String(format: "%+.2f U", pnl)
    }

    private func resolveTarget(
        text: String,
        existing: [PriceOrderSnapshot],
        isTakeProfit: Bool
    ) -> (value: Double?, error: String?) {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = isTakeProfit ? "止盈" : "止损"
        if raw.isEmpty {
            // 留空不改动已有条件单；没有旧单时表示不设置这一项。
            return (value: nil, error: nil)
        }
        guard let value = parsePrice(raw), value > 0 else {
            return (value: nil, error: "\(title)价格式无效")
        }
        if existing.count == 1 && abs(existing[0].triggerPrice - value) < 0.0000001 {
            return (value: nil, error: nil)
        }
        let ref = referencePrice
        if ref > 0 {
            if isTakeProfit {
                if isLong && value <= ref {
                    return (value: nil, error: "Long 止盈价需高于当前标记价 \(Formatters.price(ref))")
                }
                if !isLong && value >= ref {
                    return (value: nil, error: "Short 止盈价需低于当前标记价 \(Formatters.price(ref))")
                }
            } else {
                if isLong && value >= ref {
                    return (value: nil, error: "Long 止损价需低于当前标记价 \(Formatters.price(ref))")
                }
                if !isLong && value <= ref {
                    return (value: nil, error: "Short 止损价需高于当前标记价 \(Formatters.price(ref))")
                }
            }
        }
        return (value: value, error: nil)
    }

    private func submit() async {
        errorText = nil
        let orders = matchingOrders
        let existingTPs = orders.filter { $0.kind(for: livePosition) == .takeProfit }
        let existingSLs = orders.filter { $0.kind(for: livePosition) == .stopLoss }

        let tpResult = resolveTarget(text: takeProfitPriceText, existing: existingTPs, isTakeProfit: true)
        if let err = tpResult.error {
            errorText = err
            return
        }
        let slResult = resolveTarget(text: stopLossPriceText, existing: existingSLs, isTakeProfit: false)
        if let err = slResult.error {
            errorText = err
            return
        }

        guard tpResult.value != nil || slResult.value != nil else {
            if existingTPs.isEmpty && existingSLs.isEmpty {
                errorText = "请至少填写止盈价或止损价"
            } else {
                errorText = "止盈 / 止损价格没有变化，无需保存"
            }
            return
        }

        submitting = true
        let err = await session.placeTpSl(
            position: livePosition,
            takeProfit: tpResult.value,
            stopLoss: slResult.value
        )
        submitting = false
        if let err = err {
            errorText = err
        } else {
            dismiss()
        }
    }
}

/// 止盈 / 止损百分比滑杆（0-100），沿用主界面滑杆的粗轨道 + 渐变填充 + 大圆点样式。
private struct PercentSlider: View {
    @Binding var value: Double
    let tint: Color
    private let thumbSize: CGFloat = 22

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let trackWidth = max(1, width - thumbSize)
            let fraction = CGFloat(min(max(value, 0), 100) / 100)
            let thumbX = min(max(thumbSize / 2 + fraction * trackWidth, thumbSize / 2), width - thumbSize / 2)
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(AppTheme.fieldBorder.opacity(0.45))
                    .frame(height: 6)
                    .overlay(
                        Capsule(style: .continuous)
                            .stroke(Color.black.opacity(0.04), lineWidth: 1)
                    )
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [tint.opacity(0.70), tint],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(6, thumbX), height: 6)
                Circle()
                    .fill(Color.white)
                    .frame(width: thumbSize, height: thumbSize)
                    .overlay(
                        Circle()
                            .stroke(tint, lineWidth: 2)
                    )
                    .overlay(
                        Circle()
                            .fill(tint)
                            .frame(width: 6, height: 6)
                    )
                    .shadow(color: tint.opacity(0.24), radius: 5, y: 2)
                    .position(x: thumbX, y: geo.size.height / 2)
            }
            .frame(width: width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard width > 1 else { return }
                        let x = min(max(gesture.location.x - thumbSize / 2, 0), trackWidth)
                        let raw = Double(x / trackWidth) * 100
                        let rounded = min(max(raw.rounded(), 0), 100)
                        if rounded != value { value = rounded }
                    }
            )
        }
        .frame(height: 28)
        .accessibilityElement()
        .accessibilityLabel("百分比")
        .accessibilityValue("\(Int(value))%")
    }
}