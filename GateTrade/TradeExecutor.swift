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

            // 开仓前强制向 Gate 拉取最新账户余额，避免刚划转资金后仍使用旧可用余额。
            progress = .running(message: "刷新可用保证金…")
            await monitor.refreshOnce()
            let freshAvailable = max(0, monitor.account.available)
            guard freshAvailable > 0 else {
                throw GateTradeError.message("合约账户可用保证金为 0，无法开仓。若资金在现货账户，请先划转回合约账户。")
            }
            let pct = min(max(marginPercent, 0), 100)

            progress = .running(message: "设置杠杆 \(Formatters.money(leverage, digits: 0))x…")
            try await client.setLeverage(contract: contract, leverage: leverage)

            // 完全按 Gate 自己的合约参数计算，不写死费率：
            // Gate 初始保证金 = 仓位价值 / 杠杆 + 仓位价值 × taker_fee_rate（预留平仓手续费）
            // 可开仓位保证金 M 满足 M + M × 杠杆 × taker_fee_rate <= 可用保证金。
            let spec = try await client.contractSpec(contract)
            guard spec.takerFeeRate > 0 else {
                throw GateTradeError.message("无法获取 \(contract) 的合约费率 taker_fee_rate，请稍后重试。")
            }
            let mult = spec.multiplier
            let requestedMargin = freshAvailable * pct / 100.0
            let gateMaxPositionMargin = freshAvailable / (1.0 + leverage * spec.takerFeeRate)
            let marginUSDT = min(requestedMargin, gateMaxPositionMargin)
            guard marginUSDT > 0 else { throw GateTradeError.message("保证金无效") }

            // Gate 按标记价计算持仓价值；与最新价取较大值，避免价格瞬间波动导致保证金不够。
            let sizingPrice = max(lastPrice, spec.markPrice > 0 ? spec.markPrice : lastPrice)
            let orderSize = await client.calcSize(
                marginUSDT: marginUSDT,
                leverage: leverage,
                price: sizingPrice,
                multiplier: mult
            )
            guard orderSize > 0 else {
                throw GateTradeError.message(
                    "可用保证金不足：当前可用 \(Formatters.money(freshAvailable, digits: 2)) U，按 \(Formatters.money(leverage, digits: 0))x 和 \(Int(pct))% 占比不足以开 1 张 \(contract)。"
                )
            }

            await monitor.refreshOnce()
            let before = monitor.positionSize(contract: contract, direction: direction)
            let target: Int
            if direction == .long {
                target = before + orderSize
            } else {
                // short sizes may be negative in single mode
                if before <= 0 {
                    target = before - orderSize
                } else {
                    target = -orderSize
                }
            }

            var attempt = 0
            while !cancelRequested {
                attempt += 1
                progress = .running(message: "开仓 \(contract) \(direction.label) \(orderSize) 张 · 第\(attempt)次")
                let remaining = targetDelta(current: monitor.positionSize(contract: contract, direction: direction), target: target, direction: direction)
                if remaining == 0 { break }

                try await client.placeOrder(
                    contract: contract,
                    size: remaining,
                    price: "0",
                    tif: "ioc",
                    reduceOnly: false
                )

                let ok = await waitUntil(
                    timeout: openTimeout,
                    messagePrefix: "等待开仓成交"
                ) {
                    await monitor.refreshOnce()
                    return targetDelta(
                        current: monitor.positionSize(contract: contract, direction: direction),
                        target: target,
                        direction: direction
                    ) == 0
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