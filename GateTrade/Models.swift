import Foundation

enum TradeDirection: String, CaseIterable, Identifiable {
    case long
    case short

    var id: String { rawValue }

    var label: String {
        switch self {
        case .long: return "Long"
        case .short: return "Short"
        }
    }

    var chineseLabel: String {
        switch self {
        case .long: return "做多"
        case .short: return "做空"
        }
    }
}

enum SupportedContract: String, CaseIterable, Identifiable {
    case btc = "BTC_USDT"
    case eth = "ETH_USDT"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .btc: return "BTC"
        case .eth: return "ETH"
        }
    }
}

struct GateCredentials: Equatable {
    var apiKey: String
    var apiSecret: String
    var useTestnet: Bool

    var isReady: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !apiSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var baseURL: String {
        useTestnet
            ? "https://fx-api-testnet.gateio.ws/api/v4"
            : "https://api.gateio.ws/api/v4"
    }
}

struct AccountSnapshot: Equatable {
    var equity: Double { total + unrealisedPnl }
    var total: Double
    var available: Double
    var unrealisedPnl: Double
}

struct PositionSnapshot: Identifiable, Equatable {
    var id: String { "\(contract)-\(mode)" }

    var contract: String
    var mode: String
    var size: Int
    var entryPrice: Double
    var leverage: Double
    var liqPrice: Double
    var margin: Double
    var unrealisedPnl: Double
    /// 优先用接口 roe；否则 unrealised_pnl / margin
    var returnRate: Double
    var markPrice: Double

    var direction: TradeDirection {
        if mode == "dual_short" { return .short }
        if mode == "dual_long" { return .long }
        return size >= 0 ? .long : .short
    }

    var absSize: Int { abs(size) }
}

enum TriggerOrderKind: String {
    case takeProfit = "止盈"
    case stopLoss = "止损"
}

/// Gate 价格触发条件单（当前用于市价止盈 / 止损，触发后按市价平仓）。
struct PriceOrderSnapshot: Identifiable, Equatable {
    var id: String
    var contract: String
    var size: Int
    var close: Bool
    var autoSize: String?
    var triggerPrice: Double
    var rule: Int
    var priceType: Int
    var status: String
    var orderType: String?

    var conditionText: String { rule == 1 ? "≥" : "≤" }

    var priceTypeText: String {
        switch priceType {
        case 0: return "最新价"
        case 1: return "标记价"
        case 2: return "指数价"
        default: return "触发价"
        }
    }

    /// 判断这张条件单是否属于指定持仓（支持单仓模式与双仓模式）。
    func matches(_ position: PositionSnapshot) -> Bool {
        guard contract == position.contract else { return false }
        if let autoSize, !autoSize.isEmpty {
            let expected = position.direction == .long ? "close_long" : "close_short"
            return autoSize == expected
        }
        if size != 0 {
            // Gate 规则：平多仓 size < 0，平空仓 size > 0
            return position.direction == .long ? size < 0 : size > 0
        }
        // size == 0 + close == true：只有单仓模式能确定归属；双仓模式需依赖 auto_size。
        return position.mode != "dual_long" && position.mode != "dual_short"
    }

    /// 按持仓方向与触发规则判断这是止盈单还是止损单。
    func kind(for position: PositionSnapshot) -> TriggerOrderKind {
        switch position.direction {
        case .long:
            return rule == 1 ? .takeProfit : .stopLoss
        case .short:
            return rule == 2 ? .takeProfit : .stopLoss
        }
    }
}

enum TradeProgress: Equatable {
    case idle
    case running(message: String)
    case success(message: String)
    case failure(message: String)
}

enum GateTradeError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

enum ROIHelper {
    /// Gate 保证金收益率口径：|目标价-开仓价|/开仓价 × 杠杆
    static func marginROI(entry: Double, target: Double, leverage: Double) -> Double? {
        guard entry > 0, target > 0, leverage > 0 else { return nil }
        return abs(target - entry) / entry * leverage * 100.0
    }

    /// 由保证金收益率反推目标价；方向按 Gate 口径：做多止盈向上、做空止盈向下，止损反向。
    static func targetPrice(entry: Double, leverage: Double, percent: Double, isLong: Bool, isTakeProfit: Bool) -> Double? {
        guard entry > 0, leverage > 0, percent.isFinite else { return nil }
        let distance = abs(percent) / 100.0 / leverage
        let factor: Double
        if isTakeProfit {
            factor = isLong ? (1.0 + distance) : (1.0 - distance)
        } else {
            factor = isLong ? (1.0 - distance) : (1.0 + distance)
        }
        let price = entry * factor
        return price > 0 ? price : nil
    }

    /// 由目标价算带方向符号的保证金收益率：止盈为正、止损为负。
    static func signedROI(entry: Double, target: Double, leverage: Double, isLong: Bool) -> Double? {
        guard let roi = marginROI(entry: entry, target: target, leverage: leverage) else { return nil }
        let favorable = isLong ? target >= entry : target <= entry
        return favorable ? roi : -roi
    }
}

enum Formatters {
    static func money(_ value: Double, digits: Int = 4) -> String {
        String(format: "%.\(digits)f", value)
    }

    static func price(_ value: Double) -> String {
        if value >= 1000 { return String(format: "%.1f", value) }
        if value >= 1 { return String(format: "%.2f", value) }
        return String(format: "%.4f", value)
    }

    static func pct(_ value: Double) -> String {
        String(format: "%+.2f%%", value)
    }
}

/// 图表上叠加的当前持仓水平线（开仓 / 止盈 / 止损 / 强平）。
struct ChartPositionLevel: Codable, Equatable {
    /// entry / takeProfit / stopLoss / liquidation
    var kind: String
    var price: Double
    var label: String
}

// MARK: - 账户页 / 历史持仓

enum AnalyticsRange: Int, CaseIterable, Identifiable {
    case week = 7
    case month = 30
    case quarter = 90

    var id: Int { rawValue }
    var days: Int { rawValue }

    var title: String {
        switch self {
        case .week: return "7天"
        case .month: return "30天"
        case .quarter: return "3个月"
        }
    }
}

struct EquityPoint: Identifiable, Equatable {
    let id: String
    let date: Date
    let value: Double
}

struct AccountBookEntry: Equatable {
    var time: Date
    var balance: Double
    var change: Double
    var type: String
}

/// Gate `GET /futures/{settle}/position_close` 返回的一笔已平仓记录。
struct ClosedPositionSnapshot: Identifiable, Equatable {
    var id: String
    var closeTime: Date
    var firstOpenTime: Date?
    var contract: String
    var side: TradeDirection
    /// 含手续费与资金费的净盈亏（Gate `pnl` 字段）。
    var pnl: Double
    /// 纯价差盈亏（Gate `pnl_pnl`）。
    var pricePnl: Double
    /// 交易手续费（Gate `pnl_fee`，通常为负）。
    var fee: Double
    /// 资金费（Gate `pnl_fund`）。
    var funding: Double
    var maxSize: Int
    var accumSize: Int
    var openPrice: Double
    var closePrice: Double
    /// 合约张数乘数（Gate `quanto_multiplier`），用于把张数换算成名义价值。
    var contractMultiplier: Double = 0
    /// Gate 若在平仓记录中返回杠杆或保证金则优先用于计算收益率。
    var leverage: Double? = nil
    var margin: Double? = nil

    var contractDisplay: String {
        contract.replacingOccurrences(of: "_USDT", with: "")
    }

    var closedSize: Int {
        accumSize > 0 ? accumSize : maxSize
    }

    /// 收益率：优先按 Gate 返回的保证金 / 杠杆口径；没有时退化为净盈亏 / 开仓名义价值。
    var returnRate: Double? {
        if let margin, margin > 0 {
            return pnl / margin * 100.0
        }
        guard openPrice > 0, closedSize > 0, contractMultiplier > 0 else { return nil }
        let notional = openPrice * Double(closedSize) * contractMultiplier
        guard notional > 0 else { return nil }
        if let leverage, leverage > 0 {
            let usedMargin = notional / leverage
            if usedMargin > 0 { return pnl / usedMargin * 100.0 }
        }
        return pnl / notional * 100.0
    }
}

struct AccountOverview: Equatable {
    var points: [EquityPoint]
    var closedPositions: [ClosedPositionSnapshot]
    var snapshot: AccountSnapshot

    func chartPoints(equity: Double) -> [EquityPoint] {
        guard let last = points.last else { return [] }
        var result = points
        result[result.count - 1] = EquityPoint(id: last.id, date: last.date, value: equity)
        return result
    }

    var openCount: Int
    var winRate: Double
    var realisedPnl: Double
}
