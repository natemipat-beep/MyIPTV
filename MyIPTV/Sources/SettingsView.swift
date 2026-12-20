import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmLogout = false

    var body: some View {
        ZStack {
            AppBackground()

            ScrollView {
                VStack(alignment: .leading, spacing: 50) {
                    SectionHeader(title: "Account")

                    VStack(alignment: .leading, spacing: 16) {
                        infoLine("Server", model.credentials?.baseURL?.absoluteString ?? "—")
                        infoLine("Username", model.credentials?.username ?? "—")
                        infoLine("Favorites", "\(model.favorites.count)")
                    }
                    .padding(40)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 30).fill(Theme.panel))

                    Button(role: .destructive) {
                        confirmLogout = true
                    } label: {
                        Label("Log Out", systemImage: "rectangle.portrait.and.arrow.right")
                    }

                    SectionHeader(title: "Recent Errors")

                    VStack(alignment: .leading, spacing: 12) {
                        if model.logLines.isEmpty {
                            Text("No errors so far.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(model.logLines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 22, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(40)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 30).fill(Theme.panel))
                    .focusable()
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 40)
            }
        }
        .confirmationDialog("Log out of this account? Favorites are kept.",
                            isPresented: $confirmLogout) {
            Button("Log Out", role: .destructive) { model.logout() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func infoLine(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
                .frame(width: 260, alignment: .leading)
            Text(value).lineLimit(1)
        }
        .font(.title3)
    }
}
