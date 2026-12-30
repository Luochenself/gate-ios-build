import SwiftUI
import Combine
import Foundation

/// 账户信息页：总权益折线、区间开仓数量与胜率。
struct AccountView: View {
    @EnvironmentObject private var session: TradingSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    @State private var range: AnalyticsRange = .week
    @State private var overview: AccountOverview?
    @State private var loading = false
    @State private var errorText: String?
    @State private var reloadTick = 0

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 14) {
                accountHeader
                equityChartCard
                statsCard
                if let errorText {
                    errorBanner(errorText)
                }
            }
            .padding(16)
        }
        .background(
            LinearGradient(colors: [AppTheme.bgTop, AppTheme.bgBottom], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        )
        .navigationTitle("账户")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    dismiss()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.footnote.weight(.bold))
                        Text("返回")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(AppTheme.accentTint)
                }
                .buttonStyle(.plain)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    reloadTick += 1
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .foregroundStyle(AppTheme.accentTint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新账户")
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active, let last = overview?.points.last, !Calendar.current.isDateInToday(last.date) {
                reloadTick += 1
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            reloadTick += 1
        }
        .task(id: "\(range.rawValue)-\(reloadTick)") {
            await load()
        }
    }

    @MainActor
    private func load() async {
        loading = true
        errorText = nil
        let requested = range
        if let last = overview?.points.last, !Calendar.current.isDateInToday(last.date) {
            overview = nil
        }
        await fetch(requested)
    }

    @MainActor
    private func fetch(_ requested: AnalyticsRange) async {
        do {
            let result = try await session.fetchAccountOverview(for: requested)
            guard !Task.isCancelled, requested == range else { return }
            overview = result
            errorText = nil
            loading = false
        } catch {
            guard !Task.isCancelled, requested == range else { return }
            errorText = error.localizedDescription
            loading = false
        }
    }

    private var liveAccount: AccountSnapshot? {
        session.monitor.hasAccount ? session.monitor.account : overview?.snapshot
    }

    private var maskedKey: String {
        let key = session.credentials?.apiKey ?? ""
        if key.count > 8 {
            return "API Key ···\(key.suffix(4))"
        }
        return key.isEmpty ? "未配置 API Key" : "API Key 已连接"
    }

    private var accountHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(AppTheme.accentTint.opacity(0.12))
                        .frame(width: 44, height: 44)
                    Image(systemName: "wallet.pass.fill")
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(AppTheme.accentTint)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Gate 永续账户")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(AppTheme.textPrimary)
                    Text(maskedKey)
                        .font(.caption2.monospaced())
                        .foregroundStyle(AppTheme.textSecondary)
                }
                Spacer(minLength: 4)
                Text(session.monitor.accountError != nil ? "更新延迟" : (session.monitor.awaitingBalance ? "连接中" : "实时"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AppTheme.accentTint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(AppTheme.accentTint.opacity(0.10))
                    )
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("总权益 (USDT) · 含未实现盈亏")
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                Text(liveAccount.map { Formatters.money($0.equity, digits: 2) } ?? "—")
                    .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(AppTheme.textPrimary)
                    .minimumScaleFactor(0.75)
                    .lineLimit(1)
            }

            Divider()
            HStack(spacing: 16) {
                inlineMetric("可用", liveAccount.map { "\(Formatters.money($0.available, digits: 2)) U" } ?? "—")
                inlineMetric("未实现盈亏", liveAccount.map { signedMoney($0.unrealisedPnl) } ?? "—",
                             tint: pnlTint(liveAccount?.unrealisedPnl ?? 0))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            TradePanel().overlay(
                LinearGradient(colors: [AppTheme.accentTint.opacity(0.09), .clear],
                               startPoint: .topTrailing, endPoint: .center)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            )
        )
    }

    private func pnlTint(_ value: Double) -> Color {
        value == 0 ? AppTheme.textPrimary : (value > 0 ? AppTheme.successTint : AppTheme.dangerTint)
    }

    private func inlineMetric(_ title: String, _ value: String, tint: Color = AppTheme.textPrimary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(AppTheme.textSecondary)
            Text(value)
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var equityChartCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("总权益走势")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(AppTheme.textPrimary)
                Spacer()
            }

            rangePicker

            if let overview {
                EquityLineChart(points: overview.chartPoints(equity: (liveAccount ?? overview.snapshot).equity))
                    .frame(height: 218)
                Text("历史为每日余额，末点含浮盈亏 · 拖动查看")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textSecondary.opacity(0.85))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                VStack(spacing: 8) {
                    if loading {
                        ProgressView()
                        Text("加载账户数据…")
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    } else {
                        Text(errorText == nil ? "暂无走势数据" : "走势数据加载失败")
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 218)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    private var rangePicker: some View {
        HStack(spacing: 6) {
            ForEach(AnalyticsRange.allCases) { item in
                let active = range == item
                Button {
                    range = item
                } label: {
                    Text(item.title)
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
                                .stroke(active ? Color.clear : AppTheme.fieldBorder.opacity(0.7), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var statsCard: some View {
        HStack(spacing: 0) {
            statColumn(
                title: "开仓数量",
                value: overview.map { "\($0.openCount) 笔" } ?? "--",
                color: AppTheme.textPrimary
            )
            divider
            statColumn(
                title: "胜率",
                value: winRateText,
                color: winRateColor
            )
            divider
            statColumn(
                title: "已实现盈亏",
                value: overview.map { signedMoney($0.realisedPnl) } ?? "-- U",
                color: realisedColor
            )
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .background(cardBackground)
    }

    private var divider: some View {
        Rectangle()
            .fill(AppTheme.fieldBorder.opacity(0.55))
            .frame(width: 1, height: 34)
    }

    private func statColumn(title: String, value: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(AppTheme.textSecondary)
            Text(value)
                .font(.subheadline.monospacedDigit().weight(.bold))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }

    private var winRateText: String {
        guard let overview, overview.openCount > 0 else { return "--" }
        return String(format: "%.2f%%", overview.winRate)
    }

    private var winRateColor: Color {
        guard let overview, overview.openCount > 0 else { return AppTheme.textSecondary }
        return overview.winRate >= 50 ? AppTheme.successTint : AppTheme.longTint
    }

    private var realisedColor: Color {
        guard let overview else { return AppTheme.textSecondary }
        return overview.realisedPnl >= 0 ? AppTheme.successTint : AppTheme.dangerTint
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
            Text(message)
                .font(.caption)
                .lineLimit(3)
            Spacer(minLength: 4)
            Button("重试") {
                reloadTick += 1
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(AppTheme.accentTint)
            .buttonStyle(.plain)
        }
        .foregroundStyle(AppTheme.dangerTint)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AppTheme.dangerTint.opacity(0.08))
        )
    }

    private func signedMoney(_ value: Double) -> String {
        if abs(value) < 0.005 { return "0.00 U" }
        return String(format: "%+.2f U", value)
    }

    private var cardBackground: some View {
        TradePanel()
    }
}

/// 总权益日线图：带坐标轴、渐变填充、长按/拖动十字线查看某一天数据。
private struct EquityLineChart: View {
    let points: [EquityPoint]

    @State private var selectedIndex: Int?

    private let accent = AppTheme.accentTint

    var body: some View {
        GeometryReader { geo in
            let layout = EquityChartLayout(size: geo.size, points: points)
            let mapped = layout.mappedPoints
            let labelIndices = xLabelIndices(count: points.count)

            ZStack {
                // 横向网格 + 右侧价格刻度
                Path { path in
                    for idx in 0..<3 {
                        let y = layout.gridY(idx)
                        path.move(to: CGPoint(x: layout.left, y: y))
                        path.addLine(to: CGPoint(x: layout.left + layout.plotWidth, y: y))
                    }
                }
                .stroke(AppTheme.fieldBorder.opacity(0.50), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))

                if let first = mapped.first, let last = mapped.last {
                    // 渐变面积
                    Path { path in
                        path.move(to: CGPoint(x: first.x, y: layout.top + layout.plotHeight))
                        path.addLine(to: first)
                        for point in mapped.dropFirst() {
                            path.addLine(to: point)
                        }
                        path.addLine(to: CGPoint(x: last.x, y: layout.top + layout.plotHeight))
                        path.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [accent.opacity(0.22), accent.opacity(0.015)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    // 权益折线
                    Path { path in
                        path.move(to: first)
                        for point in mapped.dropFirst() {
                            path.addLine(to: point)
                        }
                    }
                    .stroke(
                        accent,
                        style: StrokeStyle(lineWidth: 2.1, lineCap: .round, lineJoin: .round)
                    )

                    // 最后一个点
                    if selectedIndex == nil {
                        Circle()
                            .fill(AppTheme.card)
                            .frame(width: 9, height: 9)
                            .overlay(Circle().stroke(accent, lineWidth: 2))
                            .position(last)
                    }
                }

                // Y 轴刻度文字
                ForEach(0..<3, id: \.self) { idx in
                    Text(layout.axisText(layout.tickValue(idx)))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(AppTheme.textSecondary)
                        .lineLimit(1)
                        .frame(width: layout.right - 4, alignment: .trailing)
                        .position(x: layout.size.width - (layout.right - 4) / 2 - 1, y: layout.gridY(idx))
                }

                // X 轴日期文字
                ForEach(labelIndices, id: \.self) { idx in
                    Text(layout.dateText(points[idx].date))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(AppTheme.textSecondary)
                        .position(
                            x: min(max(mapped[idx].x, 20), layout.left + layout.plotWidth - 20),
                            y: layout.size.height - 8
                        )
                }

                // 长按/拖动选中某一天：十字线 + 提示框
                if let idx = selectedIndex, points.indices.contains(idx), mapped.indices.contains(idx) {
                    let point = mapped[idx]
                    Path { path in
                        path.move(to: CGPoint(x: point.x, y: layout.top))
                        path.addLine(to: CGPoint(x: point.x, y: layout.top + layout.plotHeight))
                    }
                    .stroke(AppTheme.textSecondary.opacity(0.55), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))

                    Circle()
                        .fill(Color.white)
                        .frame(width: 10, height: 10)
                        .overlay(Circle().stroke(accent, lineWidth: 2.2))
                        .position(point)

                    tooltip(idx: idx, layout: layout)
                        .position(tooltipPosition(for: point, layout: layout))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if let idx = layout.nearestIndex(x: value.location.x) {
                            selectedIndex = idx
                        }
                    }
                    .onEnded { _ in
                        selectedIndex = nil
                    }
            )
        }
        .onChange(of: points.first?.date) { _ in
            selectedIndex = nil
        }
    }

    private func xLabelIndices(count: Int) -> [Int] {
        guard count > 1 else { return count == 1 ? [0] : [] }
        let raw = [0, (count - 1) / 3, ((count - 1) * 2) / 3, count - 1]
        return Array(Set(raw)).sorted()
    }

    private func tooltip(idx: Int, layout: EquityChartLayout) -> some View {
        let point = points[idx]
        let previous: EquityPoint? = idx > 0 ? points[idx - 1] : nil
        let diff = previous.map { point.value - $0.value } ?? 0
        let pct = previous.flatMap { $0.value != 0 ? diff / $0.value * 100 : nil } ?? 0
        let diffColor: Color = diff >= 0 ? Color(hex: 0x4ADE80) : Color(hex: 0xFF7A7A)
        return VStack(alignment: .leading, spacing: 1) {
            Text(layout.fullDateText(point.date))
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.88))
            Text("\(Formatters.money(point.value, digits: 2)) U")
                .font(.system(size: 11, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
            if previous != nil {
                Text(String(format: "%+.2f U (%+.2f%%)", diff, pct))
                    .font(.system(size: 9, weight: .medium).monospacedDigit())
                    .foregroundStyle(diffColor)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color(hex: 0x1F2937).opacity(0.94))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(Color.white.opacity(0.12), lineWidth: 0.6)
        )
        .fixedSize()
    }

    private func tooltipPosition(for point: CGPoint, layout: EquityChartLayout) -> CGPoint {
        let x = min(max(point.x, 72), layout.size.width - layout.right + 8)
        let above = point.y - 38
        let below = point.y + 38
        let preferredY = point.y > layout.top + 70 ? above : below
        let y = min(max(preferredY, 30), layout.size.height - layout.bottom - 24)
        return CGPoint(x: min(x, layout.size.width - 66), y: y)
    }
}

private struct EquityChartLayout {
    let size: CGSize
    let points: [EquityPoint]
    let left: CGFloat = 6
    let right: CGFloat = 50
    let top: CGFloat = 14
    let bottom: CGFloat = 24
    let low: Double
    let high: Double
    let startTime: TimeInterval
    let timeSpan: TimeInterval

    init(size: CGSize, points: [EquityPoint]) {
        self.size = size
        self.points = points
        let values = points.map(\.value)
        let rawMin = values.min() ?? 0
        let rawMax = values.max() ?? 1
        if rawMax == rawMin {
            let delta = max(abs(rawMax) * 0.01, 0.01)
            self.low = rawMin - delta
            self.high = rawMax + delta
        } else {
            let spread = rawMax - rawMin
            self.low = rawMin - spread * 0.14
            self.high = rawMax + spread * 0.14
        }
        let start = points.first?.date.timeIntervalSince1970 ?? 0
        let end = points.last?.date.timeIntervalSince1970 ?? start + 1
        self.startTime = start
        self.timeSpan = max(end - start, 1)
    }

    var plotWidth: CGFloat { max(1, size.width - left - right) }
    var plotHeight: CGFloat { max(1, size.height - top - bottom) }
    var span: Double { max(high - low, 0.0001) }

    func gridY(_ index: Int) -> CGFloat {
        top + plotHeight * CGFloat(index) / 2.0
    }

    func tickValue(_ index: Int) -> Double {
        switch index {
        case 0: return high
        case 1: return (high + low) / 2.0
        default: return low
        }
    }

    func point(at index: Int) -> CGPoint {
        let p = points[index]
        let xRatio = (p.date.timeIntervalSince1970 - startTime) / timeSpan
        let yRatio = (high - p.value) / span
        return CGPoint(
            x: left + CGFloat(xRatio) * plotWidth,
            y: top + CGFloat(yRatio) * plotHeight
        )
    }

    var mappedPoints: [CGPoint] {
        (0..<points.count).map { point(at: $0) }
    }

    func nearestIndex(x: CGFloat) -> Int? {
        guard !points.isEmpty else { return nil }
        if points.count == 1 { return 0 }
        let xs = mappedPoints.map(\.x)
        var best = 0
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (idx, px) in xs.enumerated() {
            let distance = abs(px - x)
            if distance < bestDistance {
                bestDistance = distance
                best = idx
            }
        }
        return best
    }

    func axisText(_ value: Double) -> String {
        let absValue = abs(value)
        if absValue >= 1_000_000 {
            return String(format: "%.2fM", value / 1_000_000)
        }
        if absValue >= 10_000 {
            return String(format: "%.1fk", value / 1_000)
        }
        return String(format: "%.2f", value)
    }

    func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM/dd"
        return formatter.string(from: date)
    }

    func fullDateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}