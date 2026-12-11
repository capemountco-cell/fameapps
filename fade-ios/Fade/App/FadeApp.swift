import FadeCore
import SwiftUI

@main
struct FadeApp: App {
    @StateObject private var app = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let tab = UITabBarAppearance()
        tab.configureWithOpaqueBackground()
        tab.backgroundColor = UIColor(Theme.background)
        tab.shadowColor = UIColor.white.withAlphaComponent(0.08)
        let item = UITabBarItemAppearance()
        item.normal.iconColor = UIColor.white.withAlphaComponent(0.5)
        item.normal.titleTextAttributes = [.foregroundColor: UIColor.white.withAlphaComponent(0.5), .font: UIFont.systemFont(ofSize: 12, weight: .semibold)]
        item.selected.iconColor = UIColor(Theme.accent)
        item.selected.titleTextAttributes = [.foregroundColor: UIColor(Theme.accent), .font: UIFont.systemFont(ofSize: 12, weight: .semibold)]
        tab.stackedLayoutAppearance = item
        tab.inlineLayoutAppearance = item
        tab.compactInlineLayoutAppearance = item
        UITabBar.appearance().standardAppearance = tab
        UITabBar.appearance().scrollEdgeAppearance = tab

        let nav = UINavigationBarAppearance()
        nav.configureWithTransparentBackground()
        nav.titleTextAttributes = [.foregroundColor: UIColor.white, .font: UIFont(name: "Poppins-SemiBold", size: 18) ?? .boldSystemFont(ofSize: 18)]
        nav.largeTitleTextAttributes = [.foregroundColor: UIColor.white, .font: UIFont(name: "Poppins-Bold", size: 32) ?? .boldSystemFont(ofSize: 32)]
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav
        UINavigationBar.appearance().tintColor = .white
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(app.cueLibrary)
                .environmentObject(app.videos)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .task { await app.prepare() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await app.sync() } }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        Group {
            if app.settings.proMode {
                MainTabs()
            } else {
                EasyRootView()
            }
        }
        .animation(.easeInOut(duration: 0.25), value: app.settings.proMode)
    }
}

struct MainTabs: View {
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            ClientsHomeView()
                .tabItem { Label("Cut", systemImage: "scissors") }
                .tag(0)
            NavigationStack { HistoryView() }
                .tabItem { Label("Sessions", systemImage: "list.bullet.rectangle") }
                .tag(1)
            NavigationStack { SetupHubView() }
                .tabItem { Label("Setup", systemImage: "slider.horizontal.3") }
                .tag(2)
        }
    }
}

extension AppModel {
    /// Launch work: sync data and get cue audio into memory.
    func prepare() async {
        await refreshFromServer()
        await prepareAudio()
    }

    func prepareAudio() async {
        if !cueLibrary.isComplete { await cueLibrary.syncFromServer() }
        let buffers = await cueLibrary.loadBuffers(format: AudioEngine.shared.cueFormat)
        AudioEngine.shared.setBuffers(buffers)
    }
}
