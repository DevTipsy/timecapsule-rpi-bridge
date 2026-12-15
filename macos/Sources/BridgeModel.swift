import Foundation
import UserNotifications

/// État renvoyé par GET /api/status sur le Pi (seuls les champs utiles à l'app).
struct BridgeStatus: Decodable {
    struct Capsule: Decodable { let ip: String?; let volume: String?; let free_gb: String? }
    struct Backups: Decodable { let running: Bool; let running_since: String? }
    let configured: Bool
    let hostname: String
    let state: String
    let since_s: Int
    let auth_failed: Bool
    let capsule: Capsule
    let backups: Backups
}

/// Traces de mise au point : TCB_DEBUG=1 "Pont Time Capsule.app/Contents/MacOS/TimeCapsuleBridge"
func debug(_ m: String) {
    if ProcessInfo.processInfo.environment["TCB_DEBUG"] != nil { print("[tcb] \(m)"); fflush(stdout) }
}

/// Trouve le Pi (Bonjour `_tcbridge._tcp`), interroge son état et prévient en cas de panne.
@MainActor
final class BridgeModel: NSObject, ObservableObject {
    @Published var baseURL: URL?
    @Published var status: BridgeStatus?
    @Published var lastError: String?
    @Published var searching = false

    private let browser = NetServiceBrowser()
    private var pending: [NetService] = []
    private var timer: Timer?
    private var downSince: Date?
    private var notifiedDown = false
    private var lastBackupRunning: Bool?

    private static let manualKey = "manualURL"

    override init() {
        super.init()
        browser.delegate = self
        if let s = UserDefaults.standard.string(forKey: Self.manualKey), let u = URL(string: s) {
            baseURL = u
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        search()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        Task { await refresh() }
    }

    // MARK: affichage

    var symbol: String {
        guard let s = status else { return baseURL == nil ? "externaldrive.badge.questionmark" : "externaldrive" }
        if !s.configured { return "externaldrive.badge.plus" }
        switch s.state {
        case "OK": return s.backups.running ? "externaldrive.badge.timemachine" : "externaldrive.badge.checkmark"
        case "DOWN": return "externaldrive.badge.xmark"
        default: return "externaldrive.badge.exclamationmark"
        }
    }

    var summary: String {
        if let e = lastError, status == nil { return e }
        guard let s = status else { return baseURL == nil ? "Recherche du Pi…" : "Connexion…" }
        if !s.configured { return "À configurer" }
        if s.auth_failed { return "Mot de passe de la capsule refusé" }
        switch s.state {
        case "OK": return s.backups.running ? "Sauvegarde en cours" : "Tout fonctionne"
        case "DOWN": return "La capsule ne répond pas (\(Self.human(s.since_s)))"
        default: return "Ralenti"
        }
    }

    static func human(_ s: Int) -> String {
        s >= 3600 ? "\(s / 3600) h \(s % 3600 / 60) min" : "\(max(1, s / 60)) min"
    }

    // MARK: découverte

    func search() {
        searching = true
        debug("recherche Bonjour _tcbridge._tcp")
        browser.stop()
        browser.searchForServices(ofType: "_tcbridge._tcp.", inDomain: "local.")
    }

    func setManual(_ text: String) {
        var t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { UserDefaults.standard.removeObject(forKey: Self.manualKey); search(); return }
        if !t.hasPrefix("http") { t = "http://" + t }
        guard let u = URL(string: t) else { return }
        UserDefaults.standard.set(u.absoluteString, forKey: Self.manualKey)
        baseURL = u
        Task { await refresh() }
    }

    // MARK: état

    func refresh() async {
        guard let base = baseURL else { return }
        var req = URLRequest(url: base.appendingPathComponent("api/status"))
        req.timeoutInterval = 15
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let s = try JSONDecoder().decode(BridgeStatus.self, from: data)
            status = s
            lastError = nil
            debug("état \(base): \(s.state), configuré=\(s.configured)")
            notifyIfNeeded(s)
        } catch {
            lastError = "Pi injoignable"
            debug("échec \(base): \(error)")
            status = nil
        }
    }

    private func notifyIfNeeded(_ s: BridgeStatus) {
        guard s.configured else { return }
        if s.state == "DOWN" {
            if downSince == nil { downSince = Date().addingTimeInterval(-Double(s.since_s)) }
            // Une lenteur passagère se règle seule : on ne prévient qu'au-delà de 5 minutes.
            if !notifiedDown, let d = downSince, Date().timeIntervalSince(d) > 300 {
                notifiedDown = true
                notify("La Time Capsule ne répond plus",
                       "Depuis \(Self.human(s.since_s)). Si ça dure, débranchez-la 10 secondes puis rebranchez-la.")
            }
        } else {
            if notifiedDown { notify("La Time Capsule répond de nouveau", "Le pont fonctionne.") }
            downSince = nil
            notifiedDown = false
        }
        if let was = lastBackupRunning, was, !s.backups.running, s.state == "OK" {
            notify("Sauvegarde terminée", "La Time Capsule a reçu la sauvegarde.")
        }
        lastBackupRunning = s.backups.running
    }

    private func notify(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

extension BridgeModel: NetServiceBrowserDelegate, NetServiceDelegate {
    nonisolated func netServiceBrowser(_ b: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        Task { @MainActor in
            debug("trouvé : \(service.name)")
            self.pending.append(service)
            service.delegate = self
            service.resolve(withTimeout: 10)
        }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        Task { @MainActor in
            guard UserDefaults.standard.string(forKey: Self.manualKey) == nil,
                  var host = sender.hostName else { return }
            if host.hasSuffix(".") { host.removeLast() }
            let port = sender.port
            debug("résolu : \(host):\(port)")
            self.baseURL = URL(string: port == 80 ? "http://\(host)/" : "http://\(host):\(port)/")
            self.searching = false
            self.pending.removeAll { $0 == sender }
            await self.refresh()
        }
    }

    nonisolated func netServiceBrowser(_ b: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        Task { @MainActor in
            debug("recherche impossible : \(errorDict)")
            self.searching = false
        }
    }

    nonisolated func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        Task { @MainActor in debug("résolution impossible \(sender.name) : \(errorDict)") }
    }

    nonisolated func netServiceBrowserDidStopSearch(_ b: NetServiceBrowser) {
        Task { @MainActor in self.searching = false }
    }
}
