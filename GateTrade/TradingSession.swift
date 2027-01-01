import Foundation
import Combine

@MainActor
final class TradingSession: ObservableObject {
    @Published var credentials: GateCredentials?
    @Published private(set) var loadingCredentials = true
    @Published var selectedContract: SupportedContract {
        didSet { Self.saveContract(selectedContract) }
    }
    @Published var leverage: Double {
        didSet { Self.saveLeverage(leverage) }
    }
    @Published var marginPercent: Double {
        didSet { Self.saveMarginPercent(marginPercent) }
    }
    @Published var showSettings = false
    /// USDT ≈ CNY 参考汇率，仅用于持仓收益后面的人民币折算；启动时尝试更新，失败保留近似值。
    @Published var usdtToCny: Double = 7.25

    let prices = GatePriceWS()
    let monitor = AccountMonitor()
    let executor = TradeExecutor()

    private var cancellables = Set<AnyCancellable>()
    private var multiplierCache: [String: Double] = [:]
    /// 各合约的 Gate taker_fee_rate（从合约接口读取，用于与 Gate 一致的初始保证金/手续费预留计算）。
    @Published private var takerFeeRates: [String: Double] = [:]
    @Published private var openFeeRates: [String: Double] = [:]

    private enum PrefKey {
        static let leverage = "gatetrade.leverage"
        static let marginPercent = "gatetrade.marginPercent"
        static let contract = "gatetrade.contract"
    }

    init() {
        let savedLev = UserDefaults.standard.object(forKey: PrefKey.leverage) as? Double
        let savedPct = UserDefaults.standard.object(forKey: PrefKey.marginPercent) as? Double
        let savedContract = UserDefaults.standard.string(forKey: PrefKey.contract)
            .flatMap(SupportedContract.init(rawValue:))

        selectedContract = savedContract ?? .btc
        leverage = min(max(savedLev ?? 10, 1), 100)
        marginPercent = min(max(savedPct ?? 5, 1), 100)

        prices.start()
        Task { [weak self] in
            let saved = await Task.detached(priority: .userInitiated) { KeychainStore.load() }.value
            guard let self, self.loadingCredentials else { return }
            self.credentials = saved
            self.monitor.configure(credentials: saved)
            self.loadingCredentials = false
        }

        executor.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        monitor.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        prices.objectWillChange
            .throttle(for: .milliseconds(65), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        Task { [weak self] in await self?.refreshFxRate() }
    }

    var hasCredentials: Bool { credentials?.isReady == true }

    /// 保证金占用严格按「可用保证金」计算，不使用账户总权益。
    /// 与 Gate 官方「订单起始保证金要求」一致：订单价值 × (1/杠杆 + 强平费率 + 成交费率)，
    /// 外加 0.5% 价格/取整安全垫；这里返回的是仓位起始保证金部分（订单价值/杠杆）。
    var marginUSDT: Double {
        let available = max(0, monitor.account.available)
        let requested = available * marginPercent / 100.0
        guard available > 0, leverage > 0 else { return requested }
        let liqFee = takerFeeRates[selectedContract.rawValue] ?? 0
        let openFee = openFeeRates[selectedContract.rawValue] ?? liqFee
        let costRate = 1.0 / leverage + liqFee + openFee
        let feeSafe = costRate > 0 ? (available * 0.995 / costRate) / leverage : available
        return min(requested, feeSafe)
    }

    func refreshFxRate() async {
        guard let url = URL(string: "https://open.er-api.com/v6/latest/USD") else { return }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rates = obj["rates"] as? [String: Any],
                  let cny = rates["CNY"] as? Double,
                  cny > 0
            else { return }
            usdtToCny = cny
        } catch {
            // 汇率接口不可用时继续使用近似值，避免影响交易主流程。
        }
    }

    func saveCredentials(_ creds: GateCredentials) throws {
        try KeychainStore.save(creds)
        loadingCredentials = false
        credentials = creds
        monitor.configure(credentials: creds)
    }

    func clearCredentials() {
        KeychainStore.clear()
        loadingCredentials = false
        credentials = nil
        monitor.configure(credentials: nil)
    }

    func marketOpen(direction: TradeDirection) async {
        guard let credentials else { return }
        let client = GatePrivateClient(credentials: credentials)
        let px = prices.price(for: selectedContract.rawValue)
        await executor.marketOpen(
            client: client,
            monitor: monitor,
            contract: selectedContract.rawValue,
            direction: direction,
            leverage: leverage,
            marginPercent: marginPercent,
            lastPrice: px
        )
    }

    /// 立即刷新账户可用余额/持仓，供确认弹窗和开仓前展示最新数据。
    func refreshAccountNow() async {
        await monitor.refreshOnce()
    }

    func marketClose(_ position: PositionSnapshot) async {
        guard let credentials else { return }
        let client = GatePrivateClient(credentials: credentials)
        await executor.marketClose(client: client, monitor: monitor, position: position)
    }

    /// 给指定持仓挂止盈 / 止损。返回 nil 表示成功，否则返回错误文案。
    func placeTpSl(position: PositionSnapshot, takeProfit: Double?, stopLoss: Double?) async -> String? {
        guard let credentials else { return "请先配置 Gate API" }
        let client = GatePrivateClient(credentials: credentials)
        return await executor.placeTpSl(
            client: client,
            monitor: monitor,
            position: position,
            takeProfit: takeProfit,
            stopLoss: stopLoss
        )
    }

    /// 撤销一张条件单。返回 nil 表示成功，否则返回错误文案。
    func cancelPriceOrder(_ order: PriceOrderSnapshot) async -> String? {
        guard let credentials else { return "请先配置 Gate API" }
        let client = GatePrivateClient(credentials: credentials)
        return await executor.cancelPriceOrder(client: client, monitor: monitor, order: order)
    }

    /// 获取合约张数乘数（quanto_multiplier），用于把价格差换算成 USDT 盈亏；带本地缓存。
    func contractMultiplier(for contract: String) async -> Double {
        if let cached = multiplierCache[contract], takerFeeRates[contract] != nil, openFeeRates[contract] != nil { return cached }
        guard let credentials else { return multiplierCache[contract] ?? 0 }
        let client = GatePrivateClient(credentials: credentials)
        guard let spec = try? await client.contractSpec(contract), spec.multiplier > 0 else {
            return multiplierCache[contract] ?? 0
        }
        multiplierCache[contract] = spec.multiplier
        if spec.takerFeeRate > 0 {
            takerFeeRates[contract] = spec.takerFeeRate
        }
        let userTaker = (try? await client.fetchUserTakerFeeRate(contract: contract)) ?? 0
        openFeeRates[contract] = userTaker > 0 ? userTaker : spec.takerFeeRate
        return spec.multiplier
    }

    /// 拉取账户总权益曲线、区间开仓数量与胜率（账户页）。
    /// 权益曲线按 Gate 的 account_book 实际余额数据还原为每日一个点；当前日使用实时账户总权益。
    func fetchAccountOverview(for range: AnalyticsRange) async throws -> AccountOverview {
        guard let credentials else { throw GateTradeError.message("请先配置 Gate API") }
        let client = GatePrivateClient(credentials: credentials)
        let now = Date()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let startDay = calendar.date(byAdding: .day, value: -(range.days - 1), to: today) ?? today
        let from = startDay
        async let accountTask = client.fetchAccount()
        async let bookTask = client.fetchAccountBook(from: from, to: now)
        async let closesTask = client.fetchClosedPositions(from: from, to: now)
        let account = try await accountTask
        let book = try await bookTask
        let closes = try await closesTask

        let sortedBook = book.sorted { $0.time < $1.time }
        var runningBalance = sortedBook.first.map { $0.balance - $0.change } ?? account.total
        var bookIndex = 0
        var points: [EquityPoint] = []
        points.reserveCapacity(range.days)
        for offset in 0..<range.days {
            guard let day = calendar.date(byAdding: .day, value: offset, to: startDay) else { continue }
            let nextDay = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
            while bookIndex < sortedBook.count && sortedBook[bookIndex].time < nextDay {
                runningBalance = sortedBook[bookIndex].balance
                bookIndex += 1
            }
            let isToday = calendar.isDate(day, inSameDayAs: now)
            let value = isToday ? account.equity : (sortedBook.isEmpty ? account.total : runningBalance)
            points.append(EquityPoint(id: "day-\(offset)", date: day, value: value))
        }

        // 与历史持仓页使用同一口径：统计区间内平仓记录（同一批 API 返回数据），
        // 避免「历史持仓 3 笔、账户页开仓数量 2 笔」这种跨区间开仓导致的口径不一致。
        let openedInRange = closes
        let wins = openedInRange.filter { $0.pnl > 0 }.count
        let winRate = openedInRange.isEmpty ? 0 : Double(wins) / Double(openedInRange.count) * 100.0
        let realised = openedInRange.reduce(0) { $0 + $1.pnl }

        return AccountOverview(
            points: points,
            closedPositions: openedInRange.sorted { $0.closeTime > $1.closeTime },
            snapshot: account,
            openCount: openedInRange.count,
            winRate: winRate,
            realisedPnl: realised
        )
    }

    /// 拉取历史持仓页数据（时间区间内已平仓记录，按平仓时间倒序）。
    func fetchPositionHistory(for range: AnalyticsRange) async throws -> [ClosedPositionSnapshot] {
        guard let credentials else { throw GateTradeError.message("请先配置 Gate API") }
        let client = GatePrivateClient(credentials: credentials)
        let now = Date()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let startDay = calendar.date(byAdding: .day, value: -(range.days - 1), to: today) ?? today
        let rows = try await client.fetchClosedPositions(from: startDay, to: now)
        let contracts = Set(rows.map(\.contract))
        var multipliers: [String: Double] = [:]
        for contract in contracts {
            let value = await contractMultiplier(for: contract)
            if value > 0 { multipliers[contract] = value }
        }
        let enriched = rows.map { row -> ClosedPositionSnapshot in
            var copy = row
            copy.contractMultiplier = multipliers[row.contract] ?? 0
            return copy
        }
        return enriched.sorted { $0.closeTime > $1.closeTime }
    }

    private static func saveLeverage(_ value: Double) {
        UserDefaults.standard.set(value, forKey: PrefKey.leverage)
    }

    private static func saveMarginPercent(_ value: Double) {
        UserDefaults.standard.set(value, forKey: PrefKey.marginPercent)
    }

    private static func saveContract(_ value: SupportedContract) {
        UserDefaults.standard.set(value.rawValue, forKey: PrefKey.contract)
    }
}
