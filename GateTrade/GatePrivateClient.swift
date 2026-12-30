import CryptoKit
import Foundation

struct GateContractSpec: Sendable {
    /// 张数乘数 quanto_multiplier
    let multiplier: Double
    /// 合约接口返回的 taker_fee_rate（Gate 初始保证金公式中的平仓费率，例如 0.00075）
    let takerFeeRate: Double
    /// 当前标记价格，用于和 Gate 一样按标记价估算开仓保证金
    let markPrice: Double
}

actor GatePrivateClient {
    private let apiKey: String
    private let apiSecret: String
    private let baseURL: URL
    private let settle = "usdt"
    private let session: URLSession

    init(credentials: GateCredentials, session: URLSession = .shared) {
        self.apiKey = credentials.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiSecret = credentials.apiSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        self.baseURL = URL(string: credentials.baseURL)!
        self.session = session
    }

    func fetchAccount() async throws -> AccountSnapshot {
        let json = try await requestJSON(method: "GET", path: "/futures/\(settle)/accounts")
        guard let obj = json as? [String: Any] else {
            throw GateTradeError.message("账户返回格式错误")
        }
        let rawAvailable = Self.d(obj["available"])
        // Gate 2025-09 起区分 available（逐仓可用）与 cross_available（全仓可用）；
        // 本 App 的下单走全仓保证金校验，这里取两者中较小的正数，避免高估可开保证金。
        let crossAvailable = Self.d(obj["cross_available"])
        let usableAvailable: Double
        if rawAvailable > 0 && crossAvailable > 0 {
            usableAvailable = min(rawAvailable, crossAvailable)
        } else {
            usableAvailable = max(rawAvailable, crossAvailable)
        }
        return AccountSnapshot(
            total: Self.d(obj["total"]),
            available: usableAvailable,
            unrealisedPnl: Self.d(obj["unrealised_pnl"])
        )
    }

    /// 查询账户下全部真实持仓（不限定 BTC/ETH），单仓和双仓模式都返回。
    func fetchPositions() async throws -> [PositionSnapshot] {
        let json = try await requestJSON(
            method: "GET",
            path: "/futures/\(settle)/positions",
            query: ["holding": "true", "limit": "100", "offset": "0"]
        )
        let rows: [[String: Any]]
        if let arr = json as? [[String: Any]] {
            rows = arr
        } else if let obj = json as? [String: Any], let arr = obj["data"] as? [[String: Any]] {
            rows = arr
        } else {
            rows = []
        }

        var out: [PositionSnapshot] = []
        for row in rows {
            let size = Int(Self.d(row["size"]))
            if size == 0 { continue }
            let contract = (row["contract"] as? String) ?? ""
            guard !contract.isEmpty else { continue }
            let margin = Self.d(row["margin"])
            let upnl = Self.d(row["unrealised_pnl"] ?? row["unrealized_pnl"])
            let roeRaw = row["roe"] ?? row["pnl_pnl"]
            let returnRate: Double
            if let roe = roeRaw.map(Self.d), roe.isFinite, abs(roe) > 0 || margin <= 0 {
                // Gate 有时给小数（0.12=12%），有时已是百分数；若 |roe|<5 当小数
                returnRate = abs(roe) <= 5 ? roe * 100.0 : roe
            } else if margin > 0 {
                returnRate = upnl / margin * 100.0
            } else {
                returnRate = 0
            }
            out.append(
                PositionSnapshot(
                    contract: contract,
                    mode: (row["mode"] as? String) ?? "single",
                    size: size,
                    entryPrice: Self.d(row["entry_price"]),
                    leverage: Self.d(row["leverage"]),
                    liqPrice: Self.d(row["liq_price"]),
                    margin: margin,
                    unrealisedPnl: upnl,
                    returnRate: returnRate,
                    markPrice: Self.d(row["mark_price"])
                )
            )
        }
        out.sort { lhs, rhs in
            if lhs.contract != rhs.contract { return lhs.contract < rhs.contract }
            return lhs.mode < rhs.mode
        }
        return out
    }

    /// 获取合约参数：张数乘数、Gate 合约接口的 taker_fee_rate、标记价格。
    func contractSpec(_ contract: String) async throws -> GateContractSpec {
        let json = try await requestJSON(method: "GET", path: "/futures/\(settle)/contracts/\(contract)")
        guard let obj = json as? [String: Any] else {
            throw GateTradeError.message("合约参数格式错误")
        }
        let multiplier = Self.d(obj["quanto_multiplier"])
        let feeRate = Self.d(obj["taker_fee_rate"])
        let markPrice = Self.d(obj["mark_price"])
        guard multiplier > 0 else {
            throw GateTradeError.message("无法获取 \(contract) 的合约张数乘数")
        }
        return GateContractSpec(
            multiplier: multiplier,
            takerFeeRate: feeRate > 0 ? feeRate : 0,
            markPrice: markPrice > 0 ? markPrice : 0
        )
    }

    func contractMultiplier(_ contract: String) async throws -> Double {
        try await contractSpec(contract).multiplier
    }

    func setLeverage(contract: String, leverage: Double) async throws {
        _ = try await requestJSON(
            method: "POST",
            path: "/futures/\(settle)/positions/\(contract)/leverage",
            query: ["leverage": String(format: "%g", leverage)]
        )
    }

    @discardableResult
    func placeOrder(
        contract: String,
        size: Int,
        price: String = "0",
        tif: String = "ioc",
        reduceOnly: Bool = false,
        close: Bool = false
    ) async throws -> [String: Any] {
        var body: [String: Any] = [
            "contract": contract,
            "size": size,
            "price": price,
            "tif": tif,
        ]
        if reduceOnly { body["reduce_only"] = true }
        if close { body["close"] = true }
        let json = try await requestJSON(method: "POST", path: "/futures/\(settle)/orders", body: body)
        return (json as? [String: Any]) ?? [:]
    }

    func openOrders(contract: String) async throws -> [[String: Any]] {
        let json = try await requestJSON(
            method: "GET",
            path: "/futures/\(settle)/orders",
            query: ["contract": contract, "status": "open"]
        )
        if let arr = json as? [[String: Any]] { return arr }
        if let obj = json as? [String: Any], let arr = obj["data"] as? [[String: Any]] { return arr }
        return []
    }

    func cancelOrder(contract: String, orderId: String) async throws {
        _ = try await requestJSON(
            method: "DELETE",
            path: "/futures/\(settle)/orders/\(orderId)",
            query: ["contract": contract]
        )
    }

    func cancelAllOpenOrders(contract: String) async throws {
        let orders = try await openOrders(contract: contract)
        for row in orders {
            guard let oid = row["id"].map({ "\($0)" }), !oid.isEmpty else { continue }
            try? await cancelOrder(contract: contract, orderId: oid)
        }
    }

    /// 挂「触发后按市价平掉整个持仓」的条件单（止盈 / 止损）。
    /// - Parameters:
    ///   - rule: 1 = 触发价 >= 条件价；2 = 触发价 <= 条件价（按标记价判断）。
    ///   - autoSize: 双仓模式必须传 "close_long" / "close_short"，单仓模式传 nil。
    @discardableResult
    func placeClosePriceOrder(
        contract: String,
        triggerPrice: Double,
        rule: Int,
        autoSize: String? = nil
    ) async throws -> [String: Any] {
        var initial: [String: Any] = [
            "contract": contract,
            "size": 0,
            "price": "0",
            "tif": "ioc",
        ]
        if let autoSize, !autoSize.isEmpty {
            // 双仓全平：size=0 + auto_size 指定平多/平空，并带只减仓标记；不能使用单仓的 close 字段。
            initial["auto_size"] = autoSize
            initial["reduce_only"] = true
        } else {
            // 单仓全平。
            initial["close"] = true
        }
        let body: [String: Any] = [
            "initial": initial,
            "trigger": [
                "strategy_type": 0,
                "price_type": 1,
                "price": String(format: "%.8f", triggerPrice),
                "rule": rule,
            ],
        ]
        let json = try await requestJSON(
            method: "POST",
            path: "/futures/\(settle)/price_orders",
            body: body
        )
        return (json as? [String: Any]) ?? [:]
    }

    /// 查询当前所有未触发的条件单（市价止盈 / 止损）。
    func fetchPriceOrders() async throws -> [PriceOrderSnapshot] {
        let json = try await requestJSON(
            method: "GET",
            path: "/futures/\(settle)/price_orders",
            query: ["status": "open", "limit": "100", "offset": "0"]
        )
        let rows: [[String: Any]]
        if let arr = json as? [[String: Any]] {
            rows = arr
        } else if let obj = json as? [String: Any], let arr = obj["data"] as? [[String: Any]] {
            rows = arr
        } else {
            rows = []
        }

        var out: [PriceOrderSnapshot] = []
        for row in rows {
            let initial = (row["initial"] as? [String: Any]) ?? [:]
            let trigger = (row["trigger"] as? [String: Any]) ?? [:]
            let idText = Self.s(row["id"])
            let contract = (initial["contract"] as? String) ?? (row["contract"] as? String) ?? ""
            guard !idText.isEmpty, !contract.isEmpty else { continue }
            let status = (row["status"] as? String) ?? "open"
            if status != "open" { continue }
            out.append(
                PriceOrderSnapshot(
                    id: idText,
                    contract: contract,
                    size: Int(Self.d(initial["size"])),
                    close: (initial["close"] as? Bool) ?? false,
                    autoSize: initial["auto_size"] as? String,
                    triggerPrice: Self.d(trigger["price"]),
                    rule: Int(Self.d(trigger["rule"])),
                    priceType: Int(Self.d(trigger["price_type"])),
                    status: status,
                    orderType: row["order_type"] as? String
                )
            )
        }
        return out
    }

    /// 撤销一张条件单。
    func cancelPriceOrder(orderId: String) async throws {
        _ = try await requestJSON(
            method: "DELETE",
            path: "/futures/\(settle)/price_orders/\(orderId)"
        )
    }

    /// 查询指定时间区间内的合约账户资金变动（用于还原总权益曲线）。
    /// Gate 限制单次 from/to 区间不能超过 30 天，这里自动按 29 天切片并对每片翻页。
    func fetchAccountBook(from: Date, to: Date) async throws -> [AccountBookEntry] {
        let limit = 100
        var out: [AccountBookEntry] = []
        for chunk in Self.timeChunks(from: from, to: to) {
            for page in 0..<10 {
                let json = try await requestJSON(
                    method: "GET",
                    path: "/futures/\(settle)/account_book",
                    query: [
                        "from": String(Int(chunk.start.timeIntervalSince1970)),
                        "to": String(Int(chunk.end.timeIntervalSince1970)),
                        "limit": String(limit),
                        "offset": String(page * limit),
                    ]
                )
                let rows = Self.extractRows(json)
                for row in rows {
                    out.append(
                        AccountBookEntry(
                            time: Self.date(row["time"]),
                            balance: Self.d(row["balance"]),
                            change: Self.d(row["change"]),
                            type: (row["type"] as? String) ?? ""
                        )
                    )
                }
                if rows.count < limit { break }
            }
        }
        return out
    }

    /// 查询指定时间区间内的历史平仓记录（历史持仓页 / 账户页胜率统计）。
    /// 同样按 29 天切片，避免 3 个月区间触发 Gate 的 30 天上限报错。
    func fetchClosedPositions(from: Date, to: Date) async throws -> [ClosedPositionSnapshot] {
        let limit = 100
        var out: [ClosedPositionSnapshot] = []
        for chunk in Self.timeChunks(from: from, to: to) {
            for page in 0..<10 {
                let json = try await requestJSON(
                    method: "GET",
                    path: "/futures/\(settle)/position_close",
                    query: [
                        "from": String(Int(chunk.start.timeIntervalSince1970)),
                        "to": String(Int(chunk.end.timeIntervalSince1970)),
                        "limit": String(limit),
                        "offset": String(page * limit),
                    ]
                )
                let rows = Self.extractRows(json)
                for row in rows {
                    let contract = (row["contract"] as? String) ?? ""
                    guard !contract.isEmpty else { continue }
                    let sideRaw = ((row["side"] as? String) ?? "long").lowercased()
                    let side: TradeDirection = sideRaw == "short" ? .short : .long
                    let longPrice = Self.d(row["long_price"])
                    let shortPrice = Self.d(row["short_price"])
                    let closeDate = Self.date(row["time"])
                    let openDate: Date? = {
                        guard let raw = row["first_open_time"], !(raw is NSNull) else { return nil }
                        let parsed = Self.date(raw)
                        return parsed.timeIntervalSince1970 > 0 ? parsed : nil
                    }()
                    let pnl = Self.d(row["pnl"])
                    let pnlPnl = Self.d(row["pnl_pnl"])
                    let pnlFee = Self.d(row["pnl_fee"])
                    let pnlFund = Self.d(row["pnl_fund"])
                    let accum = Int(Self.d(row["accum_size"]))
                    let maxSize = Int(Self.d(row["max_size"]))
                    let levRaw = Self.d(row["leverage"])
                    let marginRaw = Self.d(row["margin"])
                    let idText = "\(Int(closeDate.timeIntervalSince1970))-\(contract)-\(sideRaw)-\(accum)-\(String(format: "%.4f", pnl))-\(out.count)"
                    out.append(
                        ClosedPositionSnapshot(
                            id: idText,
                            closeTime: closeDate,
                            firstOpenTime: openDate,
                            contract: contract,
                            side: side,
                            pnl: pnl,
                            pricePnl: pnlPnl,
                            fee: pnlFee,
                            funding: pnlFund,
                            maxSize: maxSize,
                            accumSize: accum,
                            openPrice: side == .long ? longPrice : shortPrice,
                            closePrice: side == .long ? shortPrice : longPrice,
                            contractMultiplier: 0,
                            leverage: levRaw > 0 ? levRaw : nil,
                            margin: marginRaw > 0 ? marginRaw : nil
                        )
                    )
                }
                if rows.count < limit { break }
            }
        }
        return out
    }

    func calcSize(marginUSDT: Double, leverage: Double, price: Double, multiplier: Double) -> Int {
        guard price > 0, marginUSDT > 0, leverage > 0, multiplier > 0 else { return 0 }
        let notional = marginUSDT * leverage
        let raw = notional / (price * multiplier)
        return max(0, Int(raw.rounded(.down)))
    }

    // MARK: - Private

    private func requestJSON(
        method: String,
        path: String,
        query: [String: String] = [:],
        body: [String: Any]? = nil
    ) async throws -> Any {
        let methodUpper = method.uppercased()
        let queryItems = query
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0.value)" }
        let queryText = queryItems.joined(separator: "&")

        var bodyText = ""
        if let body {
            let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            bodyText = String(data: data, encoding: .utf8) ?? ""
        }

        let payloadHash = SHA512.hash(data: Data(bodyText.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let ts = String(Int(Date().timeIntervalSince1970))
        let signPath = path.hasPrefix("/api/v4") ? path : "/api/v4\(path)"
        let signPlain = "\(methodUpper)\n\(signPath)\n\(queryText)\n\(payloadHash)\n\(ts)"
        let key = SymmetricKey(data: Data(apiSecret.utf8))
        let sign = HMAC<SHA512>.authenticationCode(for: Data(signPlain.utf8), using: key)
            .map { String(format: "%02x", $0) }
            .joined()

        let full = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path
        guard var url = URL(string: full) else {
            throw GateTradeError.message("无效 URL")
        }
        if !queryText.isEmpty {
            url = URL(string: url.absoluteString + "?" + queryText)!
        }

        var request = URLRequest(url: url)
        request.httpMethod = methodUpper
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "KEY")
        request.setValue(ts, forHTTPHeaderField: "Timestamp")
        request.setValue(sign, forHTTPHeaderField: "SIGN")
        if methodUpper == "GET" { request.cachePolicy = .reloadIgnoringLocalCacheData }
        request.timeoutInterval = path.hasSuffix("/accounts") ? 5 : 15
        if !bodyText.isEmpty {
            request.httpBody = Data(bodyText.utf8)
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GateTradeError.message("无 HTTP 响应")
        }
        if !(200...299).contains(http.statusCode) {
            throw GateTradeError.message(Self.friendlyError(statusCode: http.statusCode, data: data))
        }
        if data.isEmpty { return [:] }
        return try JSONSerialization.jsonObject(with: data, options: [])
    }

    private static func friendlyError(statusCode: Int, data: Data) -> String {
        let raw = String(data: data, encoding: .utf8) ?? ""
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Gate 请求失败(\(statusCode))" : "Gate 请求失败(\(statusCode))：\(trimmed)"
        }
        let label = (obj["label"] as? String) ?? ""
        let detail = (obj["message"] as? String) ?? (obj["detail"] as? String) ?? ""
        let upperLabel = label.uppercased()
        let lowerDetail = detail.lowercased()
        if upperLabel == "INSUFFICIENT_AVAILABLE" || (lowerDetail.contains("margin") && lowerDetail.contains("available")) {
            let pattern = #"margin\s+([0-9]+(?:\.[0-9]+)?)\s+while\s+available\s+([0-9]+(?:\.[0-9]+)?)"#
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: detail, range: NSRange(detail.startIndex..., in: detail)),
               let needRange = Range(match.range(at: 1), in: detail),
               let availRange = Range(match.range(at: 2), in: detail) {
                let need = String(detail[needRange])
                let available = String(detail[availRange])
                return "Gate 拒绝开仓：保证金不足。本次需要 \(need) U，合约账户当前可用 \(available) U。请确认资金已划转回合约账户，或调低保证金占比/杠杆。"
            }
            return "Gate 拒绝开仓：合约账户可用保证金不足" + (detail.isEmpty ? "" : "（\(detail)）")
        }
        let fallback = detail.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : detail
        if fallback.isEmpty {
            return label.isEmpty ? "Gate 请求失败(\(statusCode))" : "Gate 请求失败(\(statusCode))：\(label)"
        }
        return label.isEmpty ? "Gate 请求失败(\(statusCode))：\(fallback)" : "Gate 请求失败(\(statusCode))：\(fallback)（\(label)）"
    }

    private static func extractRows(_ json: Any) -> [[String: Any]] {
        if let arr = json as? [[String: Any]] { return arr }
        if let obj = json as? [String: Any], let arr = obj["data"] as? [[String: Any]] { return arr }
        return []
    }

    /// Gate 的 account_book / position_close 单次查询区间不能超过 30 天。
    /// 按 29 天切片，避免 3 个月等区间直接报 `time range can not exceed 30 days`。
    private static func timeChunks(from: Date, to: Date) -> [(start: Date, end: Date)] {
        let maxSpan: TimeInterval = 29 * 86_400
        var chunks: [(start: Date, end: Date)] = []
        var start = from.timeIntervalSince1970
        let end = to.timeIntervalSince1970
        guard end >= start else { return chunks }
        while start <= end {
            let chunkEnd = min(end, start + maxSpan - 1)
            chunks.append((Date(timeIntervalSince1970: start), Date(timeIntervalSince1970: chunkEnd)))
            start = chunkEnd + 1
        }
        return chunks
    }

    private static func d(_ any: Any?) -> Double {
        if let n = any as? Double { return n }
        if let n = any as? Int { return Double(n) }
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String, let v = Double(s) { return v }
        return 0
    }

    private static func s(_ any: Any?) -> String {
        if let text = any as? String { return text }
        if let n = any as? Int { return String(n) }
        if let n = any as? NSNumber { return n.stringValue }
        return ""
    }

    /// Gate 时间戳按秒返回；兼容极少数毫秒时间戳。
    private static func date(_ any: Any?) -> Date {
        let raw = d(any)
        let seconds = raw > 1_000_000_000_000 ? raw / 1000.0 : raw
        return Date(timeIntervalSince1970: seconds)
    }
}
