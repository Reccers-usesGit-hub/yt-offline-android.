import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("quality") private var quality = 1080
    @AppStorage("theme") private var theme = AppTheme.dark.rawValue
    @AppStorage("dlSubs") private var dlSubs = true
    @AppStorage("subsOn") private var subsOn = false
    @Environment(\.palette) private var p
    @ObservedObject private var updates = UpdateChecker.shared

    var body: some View {
        NavigationStack {
            Form {
                Section("Theme") {
                    HStack(spacing: 12) {
                        ForEach(AppTheme.allCases) { t in
                            Button { withAnimation(.snappy) { theme = t.rawValue } } label: {
                                VStack(spacing: 8) {
                                    ZStack {
                                        Circle().fill(t.swatch.0)
                                        Circle().fill(t.swatch.1).frame(width: 16, height: 16)
                                    }
                                    .frame(width: 44, height: 44)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                                    .overlay(Circle().strokeBorder(p.accent, lineWidth: theme == t.rawValue ? 3 : 0).padding(-4))
                                    Text(t.title).font(.caption.weight(theme == t.rawValue ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(t.title) theme")
                            .accessibilityAddTraits(theme == t.rawValue ? .isSelected : [])
                        }
                    }
                }
                .listRowBackground(p.card)

                Section {
                    Picker("Download quality", selection: $quality) {
                        ForEach(DownloadSheet.qualities, id: \.self) { q in
                            Text(q == 2160 ? "4K" : "\(q)p" + (q == 1080 ? " (recommended)" : "")).tag(q)
                        }
                    }
                } footer: {
                    Text("Videos download at this quality or the closest lower one this device can play.")
                }
                .listRowBackground(p.card)

                Section {
                    Toggle("Download subtitles", isOn: $dlSubs)
                    Toggle("Show subtitles", isOn: $subsOn)
                } header: {
                    Text("Subtitles")
                } footer: {
                    Text("Saves the video's subtitles, plus YouTube's auto-generated ones, with each new download. Use the CC button on the player to turn them on or off. Touch and hold it to pick a language.")
                }
                .listRowBackground(p.card)

                Section("How to download") {
                    Label {
                        Text("In the YouTube app, open a video or playlist, tap **Share**, then **Offline Downloads**. (If you don't see it, scroll the app row to the end, tap **More**, and turn it on.)")
                    } icon: { Image(systemName: "square.and.arrow.up") }
                    Label {
                        Text("Or copy a link and tap **Paste** at the top of Downloads.")
                    } icon: { Image(systemName: "doc.on.clipboard") }
                    Label {
                        Text("Keep the app open while big downloads run. iOS pauses apps soon after you leave them.")
                    } icon: { Image(systemName: "exclamationmark.circle") }
                }
                .listRowBackground(p.card)

                Section("Storage") {
                    LabeledContent("Downloads", value: "\(store.videos.count) videos · \(Fmt.bytes(store.usedBytes))")
                    LabeledContent("Free on this device", value: Fmt.bytes(store.freeBytes))
                }
                .listRowBackground(p.card)

                Section {
                    switch updates.state {
                    case let .available(version, _):
                        Button { updates.install() } label: {
                            Label("Update to \(version)", systemImage: "arrow.down.circle.fill").fontWeight(.semibold)
                        }
                    case .checking:
                        HStack { Text("Checking…"); Spacer(); ProgressView() }
                    case let .downloading(_, percent):
                        HStack { Text("Downloading \(percent)%…"); Spacer(); ProgressView() }
                    default:
                        Button { Task { await updates.check() } } label: {
                            Label("Check for updates", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                } footer: {
                    switch updates.state {
                    case .available:
                        Text("Downloads the update here and opens the share sheet with the file. Send it to AppleJr (or choose Save to Files and open it from AppleJr), install it over this one, then reopen the app. The download link is copied too. Your videos stay.")
                    case .upToDate: Text("You have the newest version.")
                    case .failed: Text("Couldn't reach the update server. Check your internet and try again.")
                    default: EmptyView()
                    }
                }
                .listRowBackground(p.card)

                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                } footer: {
                    Text("Videos are kept privately inside this app. To update, sign the new version and install it over this one. Don't delete the app first, or its videos go with it.")
                }
                .listRowBackground(p.card)
            }
            .sheet(item: $updates.file) { f in
                ActivityView(items: [f.url])
                    .presentationDetents([.medium, .large])
                    .ignoresSafeArea()
            }
            .scrollContentBackground(.hidden)
            .background(p.page.ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
