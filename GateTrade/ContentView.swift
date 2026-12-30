import SwiftUI
import Foundation

private enum TradeConfirmAction: Identifiable {
    case open(TradeDirection)
    case close(PositionSnapshot)

    var id: String {
        switch self {
        case .open(let direction): return "open-\(direction.rawValue)"
        case .close(let pos): return "close-\(pos.id)"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var session: TradingSession

    @Environment(\.scenePhase) private var scenePhase
    @State private var leverageText = "10"
    @State private var tpslPosition: PositionSnapshot?
    @State private var showPositions = false
    @State private var pendingConfirm: TradeConfirmAction?
    @State private var drawerDragOffset: CGFloat = 0
    @State private var contractMultipliers: [String: Double] = [:]

    var body: some View {
        NavigationView {
            Group {
                if session.loadingCredentials {
                    ProgressView("正在读取账户…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if session.hasCredentials {
                    mainScreen
                } else {
                    onboarding
                }
            }
            .background(
                LinearGradient(colors: [AppTheme.bgTop, AppTheme.bgBottom], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            )
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        session.showSettings = true
                    } label: {
                        toolbarIcon("gearshape.fill", tint: AppTheme.accentTint)
                    }
                    .buttonStyle(.plain)
                    .disabled(session.loadingCredentials)
                    .accessibilityLabel("设置")
                }
                if session.hasCredentials {
                    ToolbarItem(placement: .topBarTrailing) {
                        HStack(spacing: 6) {
                            NavigationLink(destination: AccountView().environmentObject(session)) {
                                toolbarIcon("person.crop.circle", tint: AppTheme.accentTint)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("账户")

                            NavigationLink(destination: PositionHistoryView().environmentObject(session)) {
                                toolbarIcon("clock.arrow.circlepath", tint: AppTheme.accentTint)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("历史持仓")

                            positionsToolbarButton
                        }
                    }
                }
            }
            .sheet(isPresented: $session.showSettings) {
                SettingsView()
                    .environmentObject(session)
            }
            .sheet(item: $tpslPosition) { pos in
                TakeProfitStopLossSheet(position: pos)
                    .environmentObject(session)
            }
            .navigationViewStyle(.stack)
        }
        .onAppear {
            leverageText = Formatters.money(session.leverage, digits: 0)
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                session.prices.stop()
                session.monitor.stop()
            } else if phase == .active {
                session.prices.start()
                session.monitor.start()
            }
        }
        .onChange(of: leverageText) { text in
            if let v = Double(text), v > 0 {
                session.leverage = min(max(v, 1), 100)
            }
        }
        .onChange(of: session.leverage) { value in
            let t = Formatters.money(value, digits: 0)
            if leverageText != t { leverageText = t }
        }
        .task(id: session.hasCredentials) {
            guard session.hasCredentials else { return }
            for contract in SupportedContract.allCases.map(\.rawValue) {
                if contractMultipliers[contract] == nil {
                    let value = await session.contractMultiplier(for: contract)
                    if value > 0 { contractMultipliers[contract] = value }
                }
            }
        }
    }

    private var onboarding: some View {
        VStack(spacing: 18) {
            Spacer()
            ZStack {
                Circle()
                    .fill(AppTheme.accentTint.opacity(0.12))
                    .frame(width: 88, height: 88)
                Image(systemName: "key.fill")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(AppTheme.accentTint)
            }
            Text("请先配置 Gate API")
                .font(.title3.bold())
                .foregroundStyle(AppTheme.textPrimary)
            Text("密钥保存在本机 Keychain，用于账户监控与开平仓。")
                .font(.subheadline)
                .foregroundStyle(AppTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Button {
                session.showSettings = true
            } label: {
                Text("去设置")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous).fill(AppTheme.accentTint)
                    )
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    /// 首屏固定为「行情图 + 开平仓按钮」同屏显示，下单不用滚动。
    /// 持仓列表收在底部抽屉里，抽屉打开时上方行情图仍可见、可操作。
    private var mainScreen: some View {
        GeometryReader { proxy in
            let hasProgress = session.executor.progress != .idle
            let errorHeight: CGFloat = session.monitor.lastError == nil ? 0 : 20
            let chartHeight = max(150, min(460, proxy.size.height - 410 - (hasProgress ? 46 : 0) - errorHeight))
            let drawerHeight = min(500, max(320, proxy.size.height * 0.52))
            let drawerHiddenOffset = drawerHeight + 90
            ZStack(alignment: .bottom) {
                VStack(spacing: 8) {
                    compactHeader
                    VelaChartCard(chartHeight: chartHeight)
                    if hasProgress {
                        compactProgressCard
                    }
                    compactTradeCard
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .zIndex(0)

                // 抽屉常驻在 ZStack 里，只靠位移滑入/滑出，不再条件插入/移除，
                // 避免关闭时 transition 瞬间消失和上层 UI 重排闪烁；打开和关闭走同一套动画。
                positionsDrawer(height: drawerHeight)
                    .offset(y: showPositions ? drawerDragOffset : drawerHiddenOffset)
                    .allowsHitTesting(showPositions)
                    .accessibilityHidden(!showPositions)
                    .zIndex(1)
            }
            .overlay {
                if let pendingConfirm {
                    confirmOverlay(pendingConfirm)
                }
            }
        }
    }

    // MARK: - 顶部紧凑行情 / 账户条

    private func toolbarIcon(_ systemName: String, tint: Color) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 30, height: 30)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(tint.opacity(0.10))
            )
    }

    private var positionsToolbarButton: some View {
        let count = session.monitor.positions.count
        let tint: Color = AppTheme.accentTint
        return Button {
            if showPositions {
                closePositionsDrawer()
            } else {
                openPositionsDrawer()
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "tray.full.fill")
                    .font(.system(size: 12, weight: .semibold))
                Text("\(count)")
                    .font(.caption2.monospacedDigit().weight(.bold))
            }
            .foregroundStyle(tint)
            .frame(height: 30)
            .padding(.horizontal, 7)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(tint.opacity(showPositions ? 0.16 : 0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(showPositions ? AppTheme.accentTint.opacity(0.35) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("持仓")
    }

    private var compactHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 9) {
                priceChip(.btc)
                priceChip(.eth)
                Divider().frame(height: 34)
                VStack(alignment: .trailing, spacing: 5) {
                    balanceLine("权益", session.monitor.account.equity)
                    balanceLine("可用", session.monitor.account.available)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if let error = session.monitor.lastError {
                Text(error).lineLimit(1).font(.caption2).foregroundStyle(AppTheme.dangerTint)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(cardBackground)
    }

    private func balanceLine(_ label: String, _ value: Double) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 11)).foregroundStyle(AppTheme.textSecondary).fixedSize()
            Text(session.monitor.hasAccount && !session.monitor.awaitingBalance ? "\(Formatters.money(value, digits: 2)) U" : "—")
                .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(AppTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
    }

    private func priceChip(_ market: SupportedContract) -> some View {
        let value = session.prices.text(for: market)
        let title = market == .btc ? "BTC" : "ETH"
        let tint = session.prices.isUp(for: market.rawValue) ? AppTheme.longTint : AppTheme.shortTint
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Circle().fill(market == .btc ? Color.orange : Color.indigo).frame(width: 6, height: 6)
                Text(title).font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(AppTheme.textSecondary)
                if market == .btc {
                    Text(session.prices.status)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(session.prices.status == "实时" ? AppTheme.successTint : Color.orange)
                }
            }
            .lineLimit(1)
            Text(value)
                .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(value == "—" ? AppTheme.textSecondary : tint)
                .lineLimit(1)
                .minimumScaleFactor(0.68)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("\(title) 最新价 \(value)")
    }

    // MARK: - 紧凑下单区（与图表同屏）

    private var compactTradeCard: some View {
        VStack(spacing: 9) {
            HStack(spacing: 8) {
                Text("杠杆")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                HStack(spacing: 8) {
                    stepButton(system: "minus") {
                        session.leverage = max(1, session.leverage - 1)
                    }
                    TextField("10", text: $leverageText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.center)
                        .font(.subheadline.monospacedDigit().weight(.bold))
                        .frame(width: 46)
                        .padding(.vertical, 6)
                        .background(fieldFill)
                    stepButton(system: "plus") {
                        session.leverage = min(100, session.leverage + 1)
                    }
                    Text("x")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(AppTheme.textSecondary)
                }
                Spacer(minLength: 0)
            }

            VStack(spacing: 6) {
                HStack(alignment: .center, spacing: 6) {
                    Text("保证金占比")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.textPrimary)
                    Text("\(Int(session.marginPercent))%")
                        .font(.subheadline.monospacedDigit().weight(.bold))
                        .foregroundStyle(AppTheme.accentTint)
                    Spacer(minLength: 2)
                    Text("≈ \(Formatters.money(session.marginUSDT, digits: 2)) USDT")
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(AppTheme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                MarginSlider(value: $session.marginPercent)
            }

            HStack(spacing: 10) {
                tradeButton(title: "Long", tint: AppTheme.longTint, direction: .long)
                tradeButton(title: "Short", tint: AppTheme.shortTint, direction: .short)
            }

            Button {
                if selectedContractPositions.count == 1 {
                    pendingConfirm = .close(selectedContractPositions[0])
                } else {
                    openPositionsDrawer()
                }
            } label: {
                Text("平仓")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(AppTheme.closeTint)
                    )
            }
            .disabled(session.executor.busy)
            .opacity(session.executor.busy ? 0.45 : 1)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    @ViewBuilder
    private var compactProgressCard: some View {
        switch session.executor.progress {
        case .idle:
            EmptyView()
        case .running(let message):
            HStack(spacing: 8) {
                ProgressView()
                Text(message)
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if session.executor.busy {
                    Button("取消") {
                        session.executor.cancel()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.dangerTint)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(cardBackground)
        case .success(let message):
            statusBanner(message, color: AppTheme.successTint)
        case .failure(let message):
            statusBanner(message, color: AppTheme.dangerTint)
        }
    }

    private func statusBanner(_ message: String, color: Color) -> some View {
        Text(message)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardBackground)
    }

    private func stepButton(system: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.caption.weight(.bold))
                .foregroundStyle(AppTheme.accentTint)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(AppTheme.accentTint.opacity(0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(AppTheme.accentTint.opacity(0.18), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private func tradeButton(title: String, tint: Color, direction: TradeDirection) -> some View {
        Button {
            pendingConfirm = .open(direction)
            Task { await session.refreshAccountNow() }
        } label: {
            Label("\(direction.chineseLabel)  \(title)", systemImage: direction == .long ? "arrow.up.right" : "arrow.down.right")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(tint)
                )
        }
        .disabled(session.executor.busy)
        .opacity(session.executor.busy ? 0.55 : 1)
    }

    private var selectedContractPositions: [PositionSnapshot] {
        session.monitor.positions.filter {
            $0.contract == session.selectedContract.rawValue && $0.absSize > 0
        }
    }

    private func confirmOverlay(_ action: TradeConfirmAction) -> some View {
        ZStack {
            Color.black.opacity(0.28)
                .ignoresSafeArea()
                .onTapGesture { pendingConfirm = nil }

            VStack(spacing: 14) {
                Text(confirmTitle(action))
                    .font(.headline.weight(.bold))
                    .foregroundStyle(AppTheme.textPrimary)
                    .multilineTextAlignment(.center)
                Text(confirmMessage(action))
                    .font(.footnote)
                    .foregroundStyle(AppTheme.textSecondary)
                    .multilineTextAlignment(.center)

                HStack(spacing: 10) {
                    Button {
                        pendingConfirm = nil
                    } label: {
                        Text("取消")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(AppTheme.bgTop)
                            )
                    }
                    Button {
                        let confirmed = action
                        pendingConfirm = nil
                        performConfirmed(confirmed)
                    } label: {
                        Text("确认")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(confirmTint(action))
                            )
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: 310)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(AppTheme.card)
                    .shadow(color: Color.black.opacity(0.16), radius: 16, y: 6)
            )
            .padding(.horizontal, 24)
        }
    }

    private func confirmTitle(_ action: TradeConfirmAction) -> String {
        switch action {
        case .open: return "是否确认开仓？"
        case .close: return "是否确认平仓？"
        }
    }

    private func confirmMessage(_ action: TradeConfirmAction) -> String {
        switch action {
        case .open(let direction):
            let contract = session.selectedContract.displayName
            return "\(contract) · \(direction.label) · \(Formatters.money(session.leverage, digits: 0))x\n保证金 ≈ \(Formatters.money(session.marginUSDT, digits: 2)) USDT"
        case .close(let pos):
            return "\(pos.contract.replacingOccurrences(of: "_USDT", with: "")) \(pos.direction.label) · 全部 \(pos.absSize) 张"
        }
    }

    private func confirmTint(_ action: TradeConfirmAction) -> Color {
        switch action {
        case .open(let direction):
            return direction == .long ? AppTheme.longTint : AppTheme.shortTint
        case .close:
            return AppTheme.closeTint
        }
    }

    private func performConfirmed(_ action: TradeConfirmAction) {
        switch action {
        case .open(let direction):
            Task { await session.marketOpen(direction: direction) }
        case .close(let pos):
            Task { await session.marketClose(pos) }
        }
    }

    // MARK: - 持仓抽屉

    private func openPositionsDrawer() {
        drawerDragOffset = 0
        withAnimation(.easeOut(duration: 0.28)) { showPositions = true }
    }

    private func closePositionsDrawer() {
        withAnimation(.easeInOut(duration: 0.26)) {
            showPositions = false
            drawerDragOffset = 0
        }
    }

    private func positionsDrawer(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(AppTheme.textSecondary.opacity(0.34))
                .frame(width: 44, height: 5)
                .frame(width: 150, height: 30)
                .contentShape(Rectangle())
                .gesture(
                    // 用全局坐标，避免抽屉跟着手指下移后坐标系也移动，造成拖拽时一直回弹发抖。
                    DragGesture(minimumDistance: 2, coordinateSpace: .global)
                        .onChanged { value in
                            drawerDragOffset = min(max(0, value.translation.height), height)
                        }
                        .onEnded { value in
                            let drag = max(value.translation.height, value.predictedEndTranslation.height * 0.65)
                            if drag > 90 {
                                closePositionsDrawer()
                            } else {
                                withAnimation(.easeOut(duration: 0.18)) { drawerDragOffset = 0 }
                            }
                        }
                )
                .padding(.top, 2)

            HStack(spacing: 8) {
                sectionLabel("持仓")
                if !session.monitor.positions.isEmpty {
                    Text("共 \(session.monitor.positions.count) 个")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.textSecondary)
                }
                Spacer()
                Button {
                    closePositionsDrawer()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.bold))
                        Text("收起")
                            .font(.footnote.weight(.bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(AppTheme.accentTint)
                    )
                }
                .buttonStyle(.plain)
                .padding(.vertical, 5)
                .accessibilityLabel("收起持仓")
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            if let ordersError = session.monitor.ordersError {
                Text("条件单同步失败：\(ordersError)")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.dangerTint)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
            }

            ScrollView(showsIndicators: false) {
                VStack(spacing: 10) {
                    if session.monitor.positions.isEmpty {
                        Text("暂无持仓")
                            .font(.footnote)
                            .foregroundStyle(AppTheme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(session.monitor.positions) { pos in
                            positionRow(pos)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(AppTheme.card)
                .shadow(color: Color.black.opacity(0.16), radius: 18, y: -4)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func positionRow(_ pos: PositionSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(pos.contract.replacingOccurrences(of: "_USDT", with: ""))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(AppTheme.textPrimary)
                Text(pos.direction.label)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(pos.direction == .long ? AppTheme.longTint : AppTheme.shortTint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill((pos.direction == .long ? AppTheme.longTint : AppTheme.shortTint).opacity(0.12))
                    )
                Button {
                    pendingConfirm = .close(pos)
                } label: {
                    Text(session.executor.busy ? "…" : "平仓")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(AppTheme.closeTint)
                        )
                }
                .disabled(session.executor.busy)
                Spacer(minLength: 0)
            }

            HStack {
                Text(Formatters.pct(pos.returnRate))
                    .font(.title3.monospacedDigit().weight(.bold))
                    .foregroundStyle(pos.unrealisedPnl >= 0 ? AppTheme.successTint : AppTheme.dangerTint)
                Text("\(Formatters.money(pos.unrealisedPnl, digits: 2)) U ≈ ¥\(Formatters.money(pos.unrealisedPnl * session.usdtToCny, digits: 2))")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(pos.unrealisedPnl >= 0 ? AppTheme.successTint : AppTheme.dangerTint)
                Spacer()
                Text("\(pos.absSize) 张 · \(Formatters.money(pos.leverage, digits: 0))x")
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                metric("开仓价", Formatters.price(pos.entryPrice))
                metric("强平价", pos.liqPrice > 0 ? Formatters.price(pos.liqPrice) : "--")
                metric("保证金", "\(Formatters.money(pos.margin, digits: 2)) U")
                metric("标记价", pos.markPrice > 0 ? Formatters.price(pos.markPrice) : "--")
            }

            let orders = session.monitor.priceOrdersMatching(pos)
            if !orders.isEmpty {
                VStack(spacing: 6) {
                    ForEach(orders) { order in
                        priceOrderRow(order, for: pos)
                    }
                }
            }

            Button {
                tpslPosition = pos
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: orders.isEmpty ? "plus.circle" : "slider.horizontal.3")
                    Text(orders.isEmpty ? "挂止盈 / 止损" : "修改止盈 / 止损")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.accentTint)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(AppTheme.accentTint.opacity(0.08))
                )
            }
            .disabled(session.executor.busy)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AppTheme.bgTop)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(AppTheme.fieldBorder.opacity(0.45), lineWidth: 1)
                )
        )
    }

    private func priceOrderRow(_ order: PriceOrderSnapshot, for pos: PositionSnapshot) -> some View {
        let kind = order.kind(for: pos)
        let tint = kind == .takeProfit ? AppTheme.successTint : AppTheme.dangerTint
        let pnlTitle = kind == .takeProfit ? "预计盈利" : "预计亏损"
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(kind.rawValue)
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(tint)
                    Text("\(order.priceTypeText) \(String(format: "%.2f", order.triggerPrice))")
                        .font(.footnote.monospacedDigit().weight(.semibold))
                        .foregroundStyle(AppTheme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Text("\(pnlTitle) \(orderPnlText(order, position: pos))")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(tint)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            HStack(spacing: 10) {
                Button {
                    tpslPosition = pos
                } label: {
                    Text("修改")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AppTheme.accentTint)
                        .frame(minWidth: 46, minHeight: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(AppTheme.accentTint.opacity(0.12))
                        )
                }
                .buttonStyle(.plain)
                .disabled(session.executor.busy)
                .opacity(session.executor.busy ? 0.45 : 1)

                Button {
                    Task { _ = await session.cancelPriceOrder(order) }
                } label: {
                    Text("撤单")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AppTheme.dangerTint)
                        .frame(minWidth: 46, minHeight: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(AppTheme.dangerTint.opacity(0.12))
                        )
                }
                .buttonStyle(.plain)
                .disabled(session.executor.busy)
                .opacity(session.executor.busy ? 0.45 : 1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tint.opacity(0.07))
        )
    }

    private func orderEstimatedPnl(_ order: PriceOrderSnapshot, position pos: PositionSnapshot) -> Double? {
        let entry = pos.entryPrice
        let contracts = Double(pos.absSize)
        guard entry > 0, contracts > 0, order.triggerPrice > 0 else { return nil }
        let priceDelta = pos.direction == .long ? (order.triggerPrice - entry) : (entry - order.triggerPrice)
        let multiplier = contractMultipliers[pos.contract] ?? 0
        if multiplier > 0 {
            return priceDelta * contracts * multiplier
        }
        let notional = pos.margin * pos.leverage
        guard notional > 0 else { return nil }
        return priceDelta / entry * notional
    }

    private func orderPnlText(_ order: PriceOrderSnapshot, position pos: PositionSnapshot) -> String {
        guard let pnl = orderEstimatedPnl(order, position: pos) else { return "-- U" }
        if abs(pnl) < 0.005 { return "0.00 U" }
        return String(format: "%+.2f U", pnl)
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

    private func sectionLabel(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.caption.weight(.bold))
            .tracking(0.6)
            .foregroundStyle(AppTheme.textSecondary)
    }

    private var cardBackground: some View {
        TradePanel()
    }

    private var fieldFill: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(AppTheme.fieldBg)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(AppTheme.fieldBorder.opacity(0.8), lineWidth: 1)
            )
    }
}

/// 保证金占比滑杆：比系统 Slider 更粗的圆角轨道、渐变填充和带描边阴影的大拇指，点击/拖动都能精确定位。
private struct MarginSlider: View {
    @Binding var value: Double
    private let lower: Double = 1
    private let upper: Double = 100
    private let thumbSize: CGFloat = 22

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let trackWidth = max(1, width - thumbSize)
            let fraction = CGFloat((min(max(value, lower), upper) - lower) / (upper - lower))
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
                            colors: [AppTheme.accentTint.opacity(0.72), AppTheme.accentTint],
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
                            .stroke(AppTheme.accentTint, lineWidth: 2)
                    )
                    .overlay(
                        Circle()
                            .fill(AppTheme.accentTint)
                            .frame(width: 6, height: 6)
                    )
                    .shadow(color: AppTheme.accentTint.opacity(0.24), radius: 5, y: 2)
                    .position(x: thumbX, y: geo.size.height / 2)
            }
            .frame(width: width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard width > 1 else { return }
                        let x = min(max(gesture.location.x - thumbSize / 2, 0), trackWidth)
                        let raw = lower + Double(x / trackWidth) * (upper - lower)
                        let rounded = min(max(raw.rounded(), lower), upper)
                        if rounded != value { value = rounded }
                    }
            )
        }
        .frame(height: 28)
        .accessibilityElement()
        .accessibilityLabel("保证金占比")
        .accessibilityValue("\(Int(value))%")
    }
}

#if DEBUG
struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
            .environmentObject(TradingSession())
    }
}
#endif