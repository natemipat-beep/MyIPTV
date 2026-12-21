import SwiftUI

struct LoginView: View {
    @Environment(AppModel.self) private var model

    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var isConnecting = false
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            AppBackground()
            form
                .padding(70)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 40, style: .continuous))
                .frame(maxWidth: 1200)
        }
    }

    private var form: some View {
        VStack(spacing: 40) {
            Image(systemName: "play.tv.fill")
                .font(.system(size: 90))
                .foregroundStyle(Theme.accent)
            Text("MyIPTV")
                .font(.system(size: 64, weight: .heavy))
            Text(tr("Enter your Xtream Codes details from your provider.", "Entrez les informations Xtream Codes de votre fournisseur."))
                .foregroundStyle(.secondary)

            VStack(spacing: 20) {
                TextField(tr("Server (e.g. http://provider.com:8080)", "Serveur (p. ex. http://provider.com:8080)"), text: $server)
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                TextField(tr("Username", "Nom d’utilisateur"), text: $username)
                    .textContentType(.username)
                    .autocorrectionDisabled()
                SecureField(tr("Password", "Mot de passe"), text: $password)
                    .textContentType(.password)
            }
            .frame(maxWidth: 900)

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 1200)
            }

            Button {
                Task { await connect() }
            } label: {
                if isConnecting {
                    ProgressView()
                } else {
                    Text(tr("Connect", "Se connecter"))
                        .frame(minWidth: 300)
                }
            }
            .disabled(isConnecting || server.isEmpty || username.isEmpty || password.isEmpty)
        }
    }

    private func connect() async {
        isConnecting = true
        errorMessage = nil
        defer { isConnecting = false }

        let creds = XtreamCredentials(server: server, username: username, password: password)
        guard creds.baseURL != nil else {
            errorMessage = XtreamError.badServerURL.localizedDescription
            return
        }
        do {
            try await XtreamClient(credentials: creds).authenticate()
            model.save(credentials: creds)
        } catch {
            errorMessage = error.localizedDescription
            model.log("Login error: \(error.localizedDescription)")
        }
    }
}
