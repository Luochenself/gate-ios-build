import Foundation
import Combine

@MainActor
final class TradeExecutor: ObservableObject {
    @Published var progress: TradeProgress = .idle
    @Published var busy = false

    private let openTimeout: TimeInterval = 3
    private let closeTimeout: TimeInterval = 5
    private let pollInterval: TimeInterval = 0.35
    private var cancelRequested = false

    func cancel() {
        cancelRequested = true
        progress = .running(message: "正在取消…")
    }

    func marketOpen(
        client: GatePrivateClient,
        monitor: AccountMonitor,
        contract: String,
        direction: TradeDirection,
        leverage: Double,
        marginPercent: Double,
        lastPrice: Double
    ) async {
        guard !busy else { return }
        busy = true
        cancelRequested = false
        defer { busy = false }

        do {
            guard lastPrice > 0 else { throw GateTradeError.message("尚无最新价") }
            guard leverage > 0 else { throw GateTradeError.message("杠杆无效") }
            guard marginPercent > 0 else { throw GateTradeError.message("保证金占比无效") }

            // 1. 开仓前强制向 Gate 拉取最新可用保证金，避免刚划转资金后仍用旧余额。
            progress = .running(message: "刷新可用保证金…")
            await monitor.refreshOnce()
            let freshAvailable = max(0, monitor.account.available)
            guard freshAvailable > 0 else {
                throw GateTradeError.message("合约账户可用保证金为 0，无法开仓。若资金在现货账户，请先划转回合约账户。")
            }
            let pct = min(max(marginPercent, 0), 100)

            // 2. 保持 Gate 原有的全仓/逐仓保证金模式设置杠杆（直接传非 0 leverage 会把全仓误切成逐仓）。
            let posInfo = try? await client.fetchPositionLeverageInfo(contract: contract, direction: direction)
            let marginMode = posInfo?.marginMode ?? "cross"
            let positionMode = posInfo?.positionMode ?? "single"

            progress = .running(message: "设置杠杆 \(Formatters.money(leverage, digits: 0))x…")
            var effectiveLeverage = leverage
            if let levResult = try? await client.setLeverage(
                contract: contract,
                leverage: leverage,
                marginMode: marginMode,
                positionMode: positionMode
            ), levResult.leverage > 0 {
                effectiveLeverage = levResult.leverage
                if levResult.leverageMax > 0 {
                    effectiveLeverage = min(effectiveLeverage, levResult.leverageMax)
                }
            } else if let posInfo, posInfo.leverage > 0 {
                effectiveLeverage = posInfo.leverage
                if posInfo.leverageMax > 0 {
                    effectiveLeverage = min(effectiveLeverage, posInfo.leverageMax)
                }
            }
            if effectiveLeverage <= 0 { effectiveLeverage = leverage }

            // 3. Gate 官方「订单起始保证金要求」= 订单价值 × (1/杠杆倍数 + 强平费率 + 成交费率)。
            //    强平费率取合约 taker_fee_rate（默认 0.075%），成交费率取账户实际 taker_fee；
            //    旧版只算了强平费率、漏掉成交费率，导致每次本金增加、保证金占比顶满时少预留约 0.075% 名义价值的手续费。
            let spec = try await client.contractSpec(contract)
            guard spec.takerFeeRate > 0 else {
                throw GateTradeError.message("无法获取 \(contract) 的合约费率 taker_fee_rate，请稍后重试。")
            }
            let liqFeeRate = spec.takerFeeRate
            let userTaker = (try? await client.fetchUserTakerFeeRate(contract: contract)) ?? 0
            let openFeeRate = userTaker > 0 ? userTaker : liqFeeRate
            let tiers = (try? await client.fetchRiskLimitTiers(contract: contract)) ?? []

            let mult = spec.multiplier
            guard mult > 0 else { throw GateTradeError.message("无法获取合约张数乘数") }
            let sizingPrice = max(lastPrice, spec.markPrice > 0 ? spec.markPrice : lastPrice)
            let unitNotional = sizingPrice * mult
            guard unitNotional > 0 else { throw GateTradeError.message("合约名义价值计算异常") }

            let markForValue = spec.markPrice > 0 ? spec.markPrice : lastPrice
            let existingNotional: Double = monitor.positions
                .filter { $0.contract == contract }
                .reduce(0.0) { $0 + abs(Double($1.size) * mult * markForValue) }

            func computeImRate(forNotional notional: Double) -> Double {
                let base = 1.0 / effectiveLeverage
                guard !tiers.isEmpty else { return base }
                let exposure = existingNotional + max(0, notional)
                let tier = tiers.first(where: { exposure <= $0.riskLimit && $0.riskLimit > 0 }) ?? tiers.last
                guard let rate = tier?.initialRate, rate > 0 else { return base }
                return max(base, rate)
            }

            // 预留 0.5% 安全垫给下单瞬间价格跳动与费用取整，不贴着 100% 可用余额下单。
            let safety = 0.995
            let requestedMargin = freshAvailable * pct / 100.0
            var imRate = computeImRate(forNotional: 0)
            var notionalBudget = 0.0
            for _ in 0..<4 {
                let costRate = imRate + liqFeeRate + openFeeRate
                guard costRate > 0 else { break }
                let maxNotional = (freshAvailable * safety) / costRate
                let maxPositionMargin = maxNotional * imRate
                let positionMargin = min(requestedMargin, maxPositionMargin)
                notionalBudget = positionMargin / imRate
                imRate = computeImRate(forNotional: notionalBudget)
            }
            let orderSize = max(0, Int((notionalBudget / unitNotional).rounded(.down)))
            guard orderSize > 0 else {
                throw GateTradeError.message(
                    "可用保证金不足：当前可用 \(Formatters.money(freshAvailable, digits: 2)) U，按 \(Formatters.money(leverage, digits: 0))x 和 \(Int(pct))% 占比不足以开 1 张 \(contract)。"
                )
            }

            await monitor.refreshOnce()
            let axis: Double = direction == .long ? 1 : -1
            func currentMetric() -> Double {
                var metric = 0.0
                for p in monitor.positions where p.contract == contract {
                    if p.mode == "single" {
                        metric = Double(p.size)
                    } else if p.direction == direction {
                        metric += Double(p.absSize) * axis
                    }
                }
                return metric
            }

            let startMetric = currentMetric()
            var targetMetric = startMetric + Double(orderSize) * axis
            var maxOrderContracts = orderSize
            var attempt = 0

            while !cancelRequested, attempt < 40 {
                let cur = currentMetric()
                let delta = targetMetric - cur
                let need = Int((direction == .long ? max(0, delta) : max(0, -delta)).rounded())
                if need <= 0 { break }

                attempt += 1
                let sendAbs = max(1, min(need, maxOrderContracts))
                let sendSize = Int(Double(sendAbs) * axis)
                progress = .running(message: "开仓 \(contract) \(direction.label) \(sendAbs) 张 · 第\(attempt)次")

                do {
                    _ = try await client.placeOrder(
                        contract: contract,
                        size: sendSize,
                        price: "0",
                        tif: "ioc",
                        reduceOnly: false
                    )
                } catch let err as GateRequestError {
                    // 兜底：若仍触发 INSUFFICIENT_AVAILABLE（例如全仓挂单交叉占用、瞬时行情跳动），
                    // 按 Gate 服务端此刻返回的「需要保证金/可用保证金」精确比例缩减张数并立即重试，不再直接报错弹给用户。
                    if (err.label.uppercased() == "INSUFFICIENT_AVAILABLE" || err.userMessage.contains("保证金不足")),
                       let pair = GatePrivateClient.parseMarginAvailable(detail: err.detail),
                       pair.need > 0, pair.available >= 0 {
                        let scale = min(0.985, (pair.available / pair.need) * 0.985)
                        let reduced = max(0, min(sendAbs - 1, Int(Double(sendAbs) * scale)))
                        if reduced >= 1 {
                            maxOrderContracts = min(maxOrderContracts, reduced)
                            let achieved = direction == .long ? max(0, cur - startMetric) : max(0, startMetric - cur)
                            targetMetric = startMetric + (achieved + Double(reduced)) * axis
                            progress = .running(message: "保证金占用微调，自动按 \(reduced) 张重试…")
                            continue
                        } else {
                            let perContract = pair.need / Double(max(1, sendAbs))
                            throw GateTradeError.message(
                                "可用保证金不足：当前杠杆下开 \(sendAbs) 张约需保证金及手续费 \(Formatters.money(pair.need, digits: 2)) U，账户可用 \(Formatters.money(pair.available, digits: 2)) U（1 张约需 \(Formatters.money(perContract, digits: 2)) U）。"
                            )
                        }
                    }
                    throw err
                }

                let ok = await waitUntil(
                    timeout: openTimeout,
                    messagePrefix: "等待开仓成交"
                ) {
                    await monitor.refreshOnce()
                    let now = currentMetric()
                    let d = targetMetric - now
                    let remain = direction == .long ? max(0, d) : max(0, -d)
                    return remain.rounded() <= 0
                }
                if ok { break }

                try? await client.cancelAllOpenOrders(contract: contract)
                progress = .running(message: "未完全成交，重新挂单…")
            }

            await monitor.refreshOnce()
            if cancelRequested {
                progress = .failure(message: "已取消开仓")
            } else {
                progress = .success(message: "开仓完成")
            }
        } catch {
            // 失败后立刻刷新余额/持仓，让界面显示最新可用保证金，而不是划转前的旧值。
            await monitor.refreshOnce()
            progress = .failure(message: error.localizedDescription)
        }
    }

    func marketClose(
        client: GatePrivateClient,
        monitor: AccountMonitor,
        position: PositionSnapshot
    ) async {
        guard !busy else { return }
        busy = true
        cancelRequested = false
        defer { busy = false }

        do {
            var attempt = 0
            while !cancelRequested {
                await monitor.refreshOnce()
                let current = monitor.positions.first {
                    $0.contract == position.contract && $0.mode == position.mode
                } ?? monitor.positions.first { $0.contract == position.contract }

                guard let current, current.absSize > 0 else { break }

                attempt += 1
                let closeSize = -current.size
                progress = .running(message: "平仓 \(current.contract) \(current.absSize) 张 · 第\(attempt)次")

                try await client.placeOrder(
                    contract: current.contract,
                    size: closeSize,
                    price: "0",
                    tif: "ioc",
                    reduceOnly: true
                )

                let ok = await waitUntil(timeout: closeTimeout, messagePrefix: "等待平仓成交") {
                    await monitor.refreshOnce()
                    let left = monitor.positions.first {
                        $0.contract == position.contract && $0.mode == position.mode
                    } ?? monitor.positions.first { $0.contract == position.contract && $0.absSize > 0 }
                    return left == nil || left?.absSize == 0
                }
                if ok { break }

                try? await client.cancelAllOpenOrders(contract: position.contract)
                progress = .running(message: "未完全平仓，重新挂单…")
            }

            await monitor.refreshOnce()
            if cancelRequested {
                progress = .failure(message: "已取消平仓")
            } else {
                // 仓位平掉后，顺手撤掉挂在它上面的止盈 / 止损条件单，避免留下无效条件单。
                await cancelRelatedPriceOrders(client: client, position: position)
                await monitor.refreshOnce()
                progress = .success(message: "平仓完成")
            }
        } catch {
            progress = .failure(message: error.localizedDescription)
        }
    }

    /// 给指定持仓挂市价止盈 / 止损条件单。返回 nil 表示成功，否则返回错误文案。
    func placeTpSl(
        client: GatePrivateClient,
        monitor: AccountMonitor,
        position: PositionSnapshot,
        takeProfit: Double?,
        stopLoss: Double?
    ) async -> String? {
        guard !busy else { return "正在处理其他操作，请稍候" }
        guard takeProfit != nil || stopLoss != nil else { return "请至少填写止盈价或止损价" }
        busy = true
        cancelRequested = false
        defer { busy = false }

        var placed: [String] = []
        do {
            await monitor.refreshOnce()
            let current = monitor.positions.first {
                $0.contract == position.contract && $0.mode == position.mode && $0.absSize > 0
            } ?? monitor.positions.first { $0.contract == position.contract && $0.absSize > 0 }
            guard let current else { throw GateTradeError.message("仓位已不存在") }

            let autoSizeValue = autoSize(for: current)
            let existingOrders = monitor.priceOrdersMatching(current)

            if let tp = takeProfit {
                let sameKind = existingOrders.filter { $0.kind(for: current) == .takeProfit }
                let unchanged = sameKind.count == 1 && abs(sameKind[0].triggerPrice - tp) < 0.0000001
                if !unchanged {
                    progress = .running(message: sameKind.isEmpty ? "挂止盈条件单…" : "修改止盈条件单…")
                    await cancelOrders(client: client, orders: sameKind)
                    do {
                        _ = try await client.placeClosePriceOrder(
                            contract: current.contract,
                            triggerPrice: tp,
                            rule: current.direction == .long ? 1 : 2,
                            autoSize: autoSizeValue
                        )
                    } catch {
                        // 新止盈挂单失败时，尽量把旧止盈恢复，避免裸奔。
                        if let old = sameKind.first {
                            try? await client.placeClosePriceOrder(
                                contract: current.contract,
                                triggerPrice: old.triggerPrice,
                                rule: old.rule,
                                autoSize: old.autoSize ?? autoSizeValue
                            )
                        }
                        throw error
                    }
                    placed.append(sameKind.isEmpty ? "止盈" : "止盈已修改")
                }
            }
            if let sl = stopLoss {
                let sameKind = existingOrders.filter { $0.kind(for: current) == .stopLoss }
                let unchanged = sameKind.count == 1 && abs(sameKind[0].triggerPrice - sl) < 0.0000001
                if !unchanged {
                    progress = .running(message: sameKind.isEmpty ? "挂止损条件单…" : "修改止损条件单…")
                    await cancelOrders(client: client, orders: sameKind)
                    do {
                        _ = try await client.placeClosePriceOrder(
                            contract: current.contract,
                            triggerPrice: sl,
                            rule: current.direction == .long ? 2 : 1,
                            autoSize: autoSizeValue
                        )
                    } catch {
                        if let old = sameKind.first {
                            try? await client.placeClosePriceOrder(
                                contract: current.contract,
                                triggerPrice: old.triggerPrice,
                                rule: old.rule,
                                autoSize: old.autoSize ?? autoSizeValue
                            )
                        }
                        throw error
                    }
                    placed.append(sameKind.isEmpty ? "止损" : "止损已修改")
                }
            }

            await monitor.refreshOnce()
            if placed.isEmpty {
                progress = .success(message: "止盈 / 止损价格未变化")
            } else {
                progress = .success(message: "已保存 \(placed.joined(separator: " / "))")
            }
            return nil
        } catch {
            let prefix = placed.isEmpty ? "" : "\(placed.joined(separator: " / "))已完成；"
            let message = prefix + error.localizedDescription
            await monitor.refreshOnce()
            progress = .failure(message: message)
            return message
        }
    }

    /// 撤销一张条件单。返回 nil 表示成功，否则返回错误文案。
    func cancelPriceOrder(
        client: GatePrivateClient,
        monitor: AccountMonitor,
        order: PriceOrderSnapshot
    ) async -> String? {
        guard !busy else { return "正在处理其他操作，请稍候" }
        busy = true
        cancelRequested = false
        defer { busy = false }

        do {
            progress = .running(message: "撤销条件单…")
            try await client.cancelPriceOrder(orderId: order.id)
            await monitor.refreshOnce()
            progress = .success(message: "已撤销条件单")
            return nil
        } catch {
            progress = .failure(message: error.localizedDescription)
            return error.localizedDescription
        }
    }

    private func cancelOrders(client: GatePrivateClient, orders: [PriceOrderSnapshot]) async {
        for order in orders {
            try? await client.cancelPriceOrder(orderId: order.id)
        }
    }

    private func autoSize(for position: PositionSnapshot) -> String? {
        guard position.mode == "dual_long" || position.mode == "dual_short" else { return nil }
        return position.direction == .long ? "close_long" : "close_short"
    }

    private func cancelRelatedPriceOrders(client: GatePrivateClient, position: PositionSnapshot) async {
        guard let orders = try? await client.fetchPriceOrders() else { return }
        for order in orders where order.matches(position) {
            try? await client.cancelPriceOrder(orderId: order.id)
        }
    }

    private func targetDelta(current: Int, target: Int, direction: TradeDirection) -> Int {
        if direction == .long {
            let need = target - current
            return need > 0 ? need : 0
        } else {
            // want more short exposure (more negative or from long to short)
            let need = current - target
            return need > 0 ? -need : 0
        }
    }

    private func waitUntil(timeout: TimeInterval, messagePrefix: String, predicate: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if cancelRequested { return false }
            if await predicate() { return true }
            let left = max(0, deadline.timeIntervalSinceNow)
            progress = .running(message: "\(messagePrefix)… \(String(format: "%.1f", left))s")
            try? await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
        }
        return await predicate()
    }
}