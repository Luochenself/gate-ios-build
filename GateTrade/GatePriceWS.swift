import Foundation
import Combine

@MainActor
final class GatePriceWS: ObservableObject {
    private struct Quote {
        let price: Double
        let received: Date
        let up: Bool
    }
    @Published private var quotes: [String: Quote] = [:]
    private var streamed: [String: Date] = [:]
    private var task: URLSessionWebSocketTask?
    private var watchdog: Task<Void, Never>?
    private var fallback: [String: Task<Void, Never>] = [:]
    private var opened = Date.distantPast
    private var generation = 0

    func price(for contract: String) -> Double {
        guard let q = quotes[contract], -q.received.timeIntervalSinceNow < 6 else { return 0 }
        return q.price
    }

    func timestamp(for contract: String) -> TimeInterval {
        quotes[contract]?.received.timeIntervalSince1970 ?? 0
    }

    func text(for contract: SupportedContract) -> String {
        let value = price(for: contract.rawValue)
        return value > 0 ? String(format: contract == .btc ? "%.1f" : "%.2f", value) : "—"
    }

    func isUp(for contract: String) -> Bool { quotes[contract]?.up ?? true }

    var status: String {
        if quotes.count < SupportedContract.allCases.count { return "连接中" }
        return SupportedContract.allCases.allSatisfy {
            (streamed[$0.rawValue] ?? Date.distantPast).timeIntervalSinceNow > -3
        } ? "实时" : "轮询"
    }

    func start() {
        guard watchdog == nil else { return }
        connect()
        watchdog = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                self?.checkFeeds()
                if ticks == 15 {
                    self?.task?.sendPing { _ in }
                    ticks = 0
                }
                ticks += 1
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func stop() {
        generation += 1
        watchdog?.cancel()
        watchdog = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        fallback.values.forEach { $0.cancel() }
        fallback.removeAll()
        quotes.removeAll()
        streamed.removeAll()
    }

    private func checkFeeds() {
        let now = Date()
        var needsReconnect = task == nil
        for market in SupportedContract.allCases {
            let key = market.rawValue
            let silence = now.timeIntervalSince(streamed[key] ?? opened)
            if silence >= 10 { needsReconnect = true }
            if let q = quotes[key], now.timeIntervalSince(q.received) >= 6 {
                quotes.removeValue(forKey: key)
            }
            if streamed[key] == nil || silence >= 3 { fetchTicker(key) }
        }
        if needsReconnect && now.timeIntervalSince(opened) >= 2 { connect() }
    }

    private func connect() {
        task?.cancel(with: .goingAway, reason: nil)
        opened = Date()
        streamed.removeAll()
        let url = URL(string: "wss://fx-ws.gateio.ws/v4/ws/usdt")!
        let ws = URLSession.shared.webSocketTask(with: url)
        task = ws
        ws.resume()

        let sub: [String: Any] = [
            "time": Int(Date().timeIntervalSince1970),
            "channel": "futures.tickers",
            "event": "subscribe",
            "payload": ["BTC_USDT", "ETH_USDT"],
        ]
        if let data = try? JSONSerialization.data(withJSONObject: sub),
           let text = String(data: data, encoding: .utf8) {
            ws.send(.string(text)) { [weak self] error in
                Task { @MainActor in
                    if error != nil, self?.task === ws { self?.disconnect(ws) }
                }
            }
        }
        receiveLoop(ws)
    }

    private func disconnect(_ ws: URLSessionWebSocketTask) {
        ws.cancel(with: .goingAway, reason: nil)
        task = nil
        streamed.removeAll()
    }

    private func receiveLoop(_ ws: URLSessionWebSocketTask) {
        ws.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.task === ws else { return }
                switch result {
                case .failure:
                    self.disconnect(ws)
                case .success(let message):
                    self.handle(message)
                    if self.task === ws {
                        self.receiveLoop(ws)
                    }
                }
            }
        }
    }

    private func handle(_ message: URLSessionWebSocketTask.Message) {
        let data: Data?
        switch message {
        case .string(let text): data = text.data(using: .utf8)
        case .data(let d): data = d
        @unknown default: data = nil
        }
        guard let data,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let channel = obj["channel"] as? String,
              channel == "futures.tickers"
        else { return }

        // event=update | all : result is array of tickers
        let result = obj["result"]
        var rows: [[String: Any]] = []
        if let arr = result as? [[String: Any]] {
            rows = arr
        } else if let one = result as? [String: Any] {
            rows = [one]
        }
        for row in rows {
            let contract = (row["contract"] as? String) ?? (row["s"] as? String) ?? ""
            guard SupportedContract(rawValue: contract) != nil, let price = Self.last(row) else { continue }
            streamed[contract] = Date()
            publish(contract, price)
        }
    }

    private static func last(_ row: [String: Any]) -> Double? {
        let raw = row["last"] ?? row["c"]
        let n = (raw as? NSNumber)?.doubleValue ?? Double(raw as? String ?? "")
        guard let n, n.isFinite, n > 0 else { return nil }
        return n
    }

    private func publish(_ key: String, _ price: Double) {
        let old = quotes[key]
        if let old, old.price == price, -old.received.timeIntervalSinceNow < 2 { return }
        let up = old.map { price == $0.price ? $0.up : price > $0.price } ?? true
        quotes[key] = Quote(price: price, received: Date(), up: up)
    }

    private func fetchTicker(_ key: String) {
        guard fallback[key] == nil,
              let url = URL(string: "https://api.gateio.ws/api/v4/futures/usdt/tickers?contract=\(key)") else { return }
        let start = Date()
        let version = generation
        fallback[key] = Task { [weak self] in
            defer { if self?.generation == version { self?.fallback[key] = nil } }
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  let row = rows.first(where: { $0["contract"] as? String == key }),
                  let price = Self.last(row), let self, version == self.generation,
                  !Task.isCancelled, (self.streamed[key] ?? Date.distantPast) < start else { return }
            self.publish(key, price)
        }
    }
}
