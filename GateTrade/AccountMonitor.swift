import Foundation
import Combine

@MainActor
final class AccountMonitor: ObservableObject {
    @Published var account = AccountSnapshot(total: 0, available: 0, unrealisedPnl: 0)
    @Published var positions: [PositionSnapshot] = []
    @Published var priceOrders: [PriceOrderSnapshot] = []
    @Published private(set) var hasAccount = false
    @Published private(set) var awaitingBalance = true
    @Published private(set) var accountError: String?
    @Published private var positionsError: String?
    var lastError: String? { accountError ?? positionsError }
    @Published var ordersError: String?

    private var client: GatePrivateClient?
    private var loops: [Task<Void, Never>] = []
    private enum Feed: CaseIterable { case balance, positions, orders }
    private var applied: [Feed: Int] = [:]
    private var sequence = 0

    func configure(credentials: GateCredentials?) {
        stop()
        client = nil
        applied.removeAll()
        account = AccountSnapshot(total: 0, available: 0, unrealisedPnl: 0)
        hasAccount = false
        positions = []
        priceOrders = []
        accountError = nil
        positionsError = nil
        ordersError = nil
        guard let credentials, credentials.isReady else { return }
        client = GatePrivateClient(credentials: credentials)
        start()
    }

    func start() {
        guard client != nil, loops.isEmpty else { return }
        // 各自计时，条件单或持仓慢响应不阻塞权益更新。
        for feed in Feed.allCases {
            loops.append(Task { [weak self] in
                while !Task.isCancelled {
                    let start = Date()
                    await self?.refresh(feed)
                    let delay = max(0.1, 1 + start.timeIntervalSinceNow)
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
            })
        }
    }

    func stop() {
        awaitingBalance = true
        loops.forEach { $0.cancel() }
        loops.removeAll()
    }

    func refreshOnce() async {
        async let balance: Void = refresh(.balance)
        async let positions: Void = refresh(.positions)
        async let orders: Void = refresh(.orders)
        _ = await (balance, positions, orders)
    }

    private func refresh(_ feed: Feed) async {
        guard let client else { return }
        sequence += 1
        let id = sequence
        func accept() -> Bool {
            guard !Task.isCancelled, self.client === client, id > (applied[feed] ?? 0) else { return false }
            applied[feed] = id
            return true
        }
        do {
            switch feed {
            case .balance:
                let next = try await client.fetchAccount()
                guard accept() else { return }
                if account != next { account = next }
                if !hasAccount { hasAccount = true }
                if awaitingBalance { awaitingBalance = false }
                if accountError != nil { accountError = nil }
            case .positions:
                let next = try await client.fetchPositions()
                guard accept() else { return }
                if positions != next { positions = next }
                if positionsError != nil { positionsError = nil }
            case .orders:
                let next = try await client.fetchPriceOrders()
                guard accept() else { return }
                if priceOrders != next { priceOrders = next }
                if ordersError != nil { ordersError = nil }
            }
        } catch {
            guard accept() else { return }
            let message = error.localizedDescription
            switch feed {
            case .balance: if accountError != message { accountError = message }
            case .positions: if positionsError != message { positionsError = message }
            case .orders: if ordersError != message { ordersError = message }
            }
        }
    }

    func priceOrdersMatching(_ position: PositionSnapshot) -> [PriceOrderSnapshot] {
        priceOrders.filter { $0.matches(position) }
    }

    func positionSize(contract: String, direction: TradeDirection) -> Int {
        for p in positions where p.contract == contract {
            if p.mode == "dual_long" || p.mode == "dual_short" {
                if p.direction == direction { return p.size }
            } else {
                return p.size
            }
        }
        return 0
    }
}
