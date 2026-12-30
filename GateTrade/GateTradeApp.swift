import SwiftUI
import UIKit

/// 进入多任务 / 后台时在所有窗口最上层盖纯黑幕布，避免 App 切换器截到持仓、密钥等界面内容。
final class PrivacyShield {
    static let shared = PrivacyShield()

    private var overlays: [ObjectIdentifier: UIView] = [:]
    private var observers: [NSObjectProtocol] = []
    private var installed = false

    func install() {
        guard !installed else { return }
        installed = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.show()
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.hide()
        })
    }

    private func windows() -> [UIWindow] {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
    }

    private func show() {
        for window in windows() {
            let key = ObjectIdentifier(window)
            if let cover = overlays[key] {
                cover.frame = window.bounds
                window.bringSubviewToFront(cover)
                continue
            }
            let cover = UIView(frame: window.bounds)
            cover.backgroundColor = .black
            cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            cover.isUserInteractionEnabled = true
            cover.accessibilityIdentifier = "PrivacyShield"
            window.addSubview(cover)
            window.bringSubviewToFront(cover)
            overlays[key] = cover
        }
    }

    private func hide() {
        for cover in overlays.values {
            cover.removeFromSuperview()
        }
        overlays.removeAll()
    }
}

@main
struct GateTradeApp: App {
    @StateObject private var session = TradingSession()

    init() {
        PrivacyShield.shared.install()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(session)
        }
    }
}
