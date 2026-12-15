import SwiftUI
import WebKit

@main
struct TimeCapsuleBridgeApp: App {
    @StateObject private var model = BridgeModel()

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model)
        } label: {
            Image(systemName: model.symbol)
        }

        Window("Pont Time Capsule", id: "dashboard") {
            DashboardView(model: model)
                .frame(minWidth: 760, minHeight: 620)
        }
        .defaultSize(width: 980, height: 760)
    }
}

struct MenuContent: View {
    @ObservedObject var model: BridgeModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.summary)
        if let s = model.status, s.configured, let free = s.capsule.free_gb {
            Text("\(s.capsule.volume ?? "Capsule") · \(free) Go libres")
        }
        Divider()
        Button("Ouvrir le tableau de bord…") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "dashboard")
        }
        .keyboardShortcut("d")
        if let u = model.baseURL {
            Button("Ouvrir dans le navigateur") { NSWorkspace.shared.open(u) }
        }
        Button("Rechercher le Pi à nouveau") { model.search() }
        Divider()
        Button("Quitter") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

struct DashboardView: View {
    @ObservedObject var model: BridgeModel
    @State private var manual = ""

    var body: some View {
        if let url = model.baseURL {
            WebView(url: url)
        } else {
            VStack(spacing: 16) {
                ProgressView()
                Text("Recherche du Pont Time Capsule sur le réseau…").font(.title3)
                Text("Le Raspberry Pi doit être allumé et branché au même réseau que ce Mac.")
                    .foregroundStyle(.secondary)
                HStack {
                    TextField("ou son adresse : timecapsule.local", text: $manual)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 280)
                        .onSubmit { model.setManual(manual) }
                    Button("Ouvrir") { model.setManual(manual) }
                }
            }
            .padding(40)
        }
    }
}

/// Affiche la page web du Pi : toute la logique (assistant, tableau de bord) vit sur le Pi.
struct WebView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> WKWebView {
        let v = WKWebView()
        v.load(URLRequest(url: url))
        return v
    }

    func updateNSView(_ v: WKWebView, context: Context) {
        if v.url?.host != url.host || v.url?.port != url.port { v.load(URLRequest(url: url)) }
    }
}
