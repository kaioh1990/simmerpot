import SwiftUI
import UIKit

/// Where the manual is being opened: the chapter list, or one chapter directly.
enum ManualRoute: Equatable, Identifiable {
    case list
    case chapter(String)

    var id: String { chapterID ?? "list" }

    var chapterID: String? {
        if case .chapter(let id) = self { return id }
        return nil
    }
}

struct ContentView: View {
    @Environment(CookerModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    @State private var showWiFiSetup = false
    @State private var showDirectConnection = false
    @State private var showSettings = false
    @State private var manualRoute: ManualRoute?

    private static let manualChapters = ManualChapter.loadAll()

    var body: some View {
        AdaptiveContainer { size in
            let isWide = size.width >= 700
            rootContent(isWide: isWide)
                .safeAreaInset(edge: .top, spacing: 0) {
                    topBar
                }
        }
        .task { model.start() }
        .onAppear {
            // Siri can start the app in the background: don't poll then.
            let active = scenePhase == .active
            model.setSceneActive(active)
            AppStatus.shared.isForeground = active
        }
        .onChange(of: scenePhase) { _, newPhase in
            let active = newPhase == .active
            model.setSceneActive(active)
            AppStatus.shared.isForeground = active
        }
        .sheet(isPresented: $showWiFiSetup) {
            WiFiSetupView { model.rescan() }
        }
        // Presented over the controls, not instead of them, so the choices made
        // there survive and Off is one tap away.
        .fullScreenCover(item: $manualRoute) { route in
            AdaptiveContainer { size in
                ManualScreen(
                    chapters: Self.manualChapters,
                    initialChapterID: route.chapterID,
                    isWide: size.width >= 700,
                    onClose: { manualRoute = nil }
                )
            }
        }
        .sheet(isPresented: Binding(
            get: { Features.directConnection && showDirectConnection },
            set: { showDirectConnection = $0 }
        )) {
            DirectConnectionView()
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(onOpenManual: {
                showSettings = false
                manualRoute = .list
            })
        }
    }

    /// The gear button. Placed with a safe-area inset so it never sits under
    /// the status cluster on either screen of a foldable phone.
    private var topBar: some View {
        HStack {
            Spacer()
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.title3)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func rootContent(isWide: Bool) -> some View {
        if model.isDemo {
            MainScreen(
                isDemo: true,
                isWide: isWide,
                onLearnMoreTimer: { manualRoute = .chapter("04-the-timer") }
            )
        } else {
            switch model.phase {
            case .searching:
                SearchingView(onSetUpWiFi: { showWiFiSetup = true })
            case .notFound:
                NotFoundView(
                    isWide: isWide,
                    onSetUpWiFi: { showWiFiSetup = true },
                    onUseWithoutWiFi: { showDirectConnection = true },
                    onOpenManual: { manualRoute = .chapter("06-if-it-cant-find-your-cooker") }
                )
            case .connected, .unreachable:
                MainScreen(
                    isDemo: false,
                    isWide: isWide,
                    onSetUpWiFi: { showWiFiSetup = true },
                    onLearnMoreTimer: { manualRoute = .chapter("04-the-timer") }
                )
            }
        }
    }
}

/// Lays out from the actual container size inside the system safe area, so
/// content stays clear of the status cluster on either edge of the Duo. Only
/// the background extends underneath it. Never consults UIScreen, the device
/// model, orientation, or idiom.
struct AdaptiveContainer<Content: View>: View {
    @ViewBuilder let content: (CGSize) -> Content

    var body: some View {
        GeometryReader { proxy in
            content(proxy.size)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }
}

struct SearchingView: View {
    let onSetUpWiFi: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
            Text("Looking for your slow cooker…")
                .font(.headline)
            Text("Checking your saved cooker, then scanning your home Wi-Fi.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Set up cooker Wi-Fi") {
                onSetUpWiFi()
            }
            .buttonStyle(.bordered)
            .padding(.top, 8)
        }
        .padding()
        .frame(maxWidth: 440)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct NotFoundView: View {
    @Environment(CookerModel.self) private var model
    @State private var manualAddress = ""
    let isWide: Bool
    let onSetUpWiFi: () -> Void
    let onUseWithoutWiFi: () -> Void
    let onOpenManual: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "frying.pan")
                    .font(.system(size: 44))
                    .foregroundStyle(.secondary)

                Text("No slow cooker found")
                    .font(.title2.bold())

                VStack(alignment: .leading, spacing: 10) {
                    TipRow(text: "Make sure the cooker is plugged in.")
                    TipRow(text: "Join the same home Wi-Fi network as the cooker.")
                    TipRow(text: "Allow Local Network access for Simmerpot in Settings.")
                    TipRow(text: "If the cooker's Wi-Fi light is flashing amber, set up its Wi-Fi.")
                }

                Button("Learn more") {
                    onOpenManual()
                }
                .buttonStyle(.plain)
                .font(.footnote)
                .foregroundStyle(.tint)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Enter the cooker's address")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField("192.168.1.42", text: $manualAddress)
                            .textFieldStyle(.roundedBorder)
                            .keyboardType(.numbersAndPunctuation)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.go)
                            .onSubmit { connect() }
                        Button("Connect") {
                            connect()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(manualAddress.trimmingCharacters(in: .whitespaces).isEmpty)
                    }

                    if let error = model.errorText, !error.isEmpty {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }
                }

                Button("Search again") {
                    model.rescan()
                }
                .buttonStyle(.bordered)

                if Features.directConnection {
                    Button("Use without Wi-Fi") {
                        onUseWithoutWiFi()
                    }
                    .buttonStyle(.bordered)
                }

                Button("Set up cooker Wi-Fi") {
                    onSetUpWiFi()
                }
                .buttonStyle(.bordered)

                Button("Try demo") {
                    model.enterDemo()
                }
                .buttonStyle(.bordered)
            }
            .padding()
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
    }

    private func connect() {
        let address = manualAddress
        Task { _ = await model.connectManual(address: address) }
    }
}

private struct TipRow: View {
    let text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "checkmark.circle")
                .foregroundStyle(.secondary)
            Text(text)
                .font(.subheadline)
        }
        .accessibilityElement(children: .combine)
    }
}

struct DemoBanner: View {
    var body: some View {
        Label("Demo – not a real cooker", systemImage: "flask")
            .font(.subheadline.bold())
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .background(Color.orange.opacity(0.22), in: RoundedRectangle(cornerRadius: 12))
            .foregroundStyle(.orange)
            .accessibilityAddTraits(.isHeader)
    }
}
