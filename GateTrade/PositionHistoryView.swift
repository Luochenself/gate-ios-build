import SwiftUI
import Foundation

/// 历史持仓页：展示 Gate `position_close` 返回的已平仓历史记录。
struct PositionHistoryView: View {
    @EnvironmentObject private var session: TradingSession
    @Environment(\.dismiss) private var dismiss

    @State private var range: AnalyticsRange = .month
    @State private var items: [ClosedPositionSnapshot] = []
    @State private var loading = false
    @State private var errorText: String?
    @State private var reloadTick = 0

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                rangePicker
                if !items.isEmpty {
                    summaryCard
                }
                if let errorText {
                    errorBanner(errorText)
                }
                if loading && items.isEmpty {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("加载历史持仓…")
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                } else if items.isEmpty && errorText == nil && !loading {
                    emptyState
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(items) { item in
                            historyRow(item)
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(
            LinearGradient(colors: [AppTheme.bgTop, AppTheme.bgBottom], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        )
        .navigationTitle("历史持仓")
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
                .accessibilityLabel("刷新历史持仓")
            }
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
        do {
            let rows = try await session.fetchPositionHistory(for: requested)
            guard !Task.isCancelled, requested == range else { return }
            items = rows
            loading = false
        } catch {
            guard !Task.isCancelled, requested == range else { return }
            errorText = error.localizedDescription
            loading = false
        }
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

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("已实现盈亏 · USDT")
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.textSecondary)
            Text(signedMoney(totalPnl))
                .font(.system(size: 28, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(totalPnl >= 0 ? AppTheme.successTint : AppTheme.dangerTint)
                .lineLimit(1).minimumScaleFactor(0.7)
            Divider()
            HStack(spacing: 0) {
                summaryColumn("平仓笔数", "\(items.count) 笔", color: AppTheme.textPrimary)
                divider
                summaryColumn("胜率", winRateText, color: winRateColor)
                divider
                summaryColumn("盈利笔数", "\(items.filter { $0.pnl > 0 }.count) 笔", color: AppTheme.successTint)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    private var divider: some View {
        Rectangle()
            .fill(AppTheme.fieldBorder.opacity(0.55))
            .frame(width: 1, height: 34)
    }

    private func summaryColumn(_ title: String, _ value: String, color: Color) -> some View {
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

    private var totalPnl: Double {
        items.reduce(0) { $0 + $1.pnl }
    }

    private var winRateText: String {
        guard !items.isEmpty else { return "--" }
        let wins = items.filter { $0.pnl > 0 }.count
        return String(format: "%.2f%%", Double(wins) / Double(items.count) * 100.0)
    }

    private var winRateColor: Color {
        guard !items.isEmpty else { return AppTheme.textSecondary }
        let wins = items.filter { $0.pnl > 0 }.count
        let rate = Double(wins) / Double(items.count) * 100.0
        return rate >= 50 ? AppTheme.successTint : AppTheme.longTint
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 32, weight: .regular))
                .foregroundStyle(AppTheme.textSecondary.opacity(0.75))
            Text("暂无历史持仓")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Text("当前时间范围内没有已平仓记录")
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 50)
    }

    private func historyRow(_ item: ClosedPositionSnapshot) -> some View {
        let sideColor: Color = item.side == .long ? AppTheme.longTint : AppTheme.shortTint
        let pnlColor: Color = item.pnl >= 0 ? AppTheme.successTint : AppTheme.dangerTint
        let rateColor: Color = {
            guard let rate = item.returnRate else { return AppTheme.textSecondary }
            return rate >= 0 ? AppTheme.successTint : AppTheme.dangerTint
        }()
        let fundingColor: Color = {
            guard abs(item.funding) >= 0.005 else { return AppTheme.textSecondary }
            return item.funding >= 0 ? AppTheme.successTint : AppTheme.dangerTint
        }()
        let pricePnlColor: Color = item.pricePnl >= 0 ? AppTheme.successTint : AppTheme.dangerTint
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 6) {
                HStack(spacing: 6) {
                    Text(item.contractDisplay)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(AppTheme.textPrimary)
                    Text(item.side.label)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(sideColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(sideColor.opacity(0.12))
                        )
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(signedMoney(item.pnl))
                        .font(.subheadline.monospacedDigit().weight(.bold))
                        .foregroundStyle(pnlColor)
                        .lineLimit(1)
                    Text("收益率 \(returnRateText(item))")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(rateColor)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 8) {
                rowMetric("开仓价", Formatters.price(item.openPrice))
                rowMetric("平仓价", Formatters.price(item.closePrice))
                rowMetric("数量", "\(item.closedSize) 张")
            }

            HStack(spacing: 8) {
                rowMetric("手续费", signedMoney(item.fee), valueColor: AppTheme.textPrimary)
                rowMetric("资金费", signedMoney(item.funding), valueColor: fundingColor)
                rowMetric("价差", signedMoney(item.pricePnl), valueColor: pricePnlColor)
            }

            HStack(spacing: 8) {
                Text(formatDate(item.closeTime))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(AppTheme.textSecondary)
                Spacer(minLength: 4)
                if let duration = holdDuration(item) {
                    Text("持仓 \(duration)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }
        }
        .padding(12)
        .background(cardBackground)
    }

    private func returnRateText(_ item: ClosedPositionSnapshot) -> String {
        guard let rate = item.returnRate else { return "--" }
        return String(format: "%+.2f%%", rate)
    }

    private func rowMetric(_ title: String, _ value: String, valueColor: Color = AppTheme.textPrimary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(AppTheme.textSecondary)
            Text(value)
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    private func holdDuration(_ item: ClosedPositionSnapshot) -> String? {
        guard let open = item.firstOpenTime else { return nil }
        let interval = item.closeTime.timeIntervalSince(open)
        guard interval > 0 else { return nil }
        if interval >= 86_400 {
            return String(format: "%.1f天", interval / 86_400)
        }
        if interval >= 3_600 {
            return String(format: "%.1f小时", interval / 3_600)
        }
        return "\(max(1, Int(interval / 60)))分钟"
    }

    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private func signedMoney(_ value: Double) -> String {
        if abs(value) < 0.005 { return "0.00 U" }
        return String(format: "%+.2f U", value)
    }

    private var cardBackground: some View {
        TradePanel()
    }
}