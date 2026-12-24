import SwiftUI

struct SignInView: View {
    private enum Field { case email, password }

    @Environment(AppModel.self) private var model
    @State private var email = ""
    @State private var password = ""
    @State private var isSigningIn = false
    @State private var error: String?
    @FocusState private var focus: Field?

    private var canSignIn: Bool { !isSigningIn && !email.isEmpty && !password.isEmpty }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "message.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(Style.outgoingBubble)
                        .accessibilityHidden(true)
                    Text("Sign In to VoIP.ms").font(.title.bold())
                    Text("Read and send the texts of your VoIP.ms numbers.")
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .listRowBackground(Color.clear)

            Section {
                step(1, "Open the [API settings at VoIP.ms](https://voip.ms/m/api.php) and turn on API access.")
                step(2, "Set an API password there. It should be different from your account password.")
                step(3, "Add **0.0.0.0** to the allowed IP addresses, so the app works from any network.")
            } header: {
                Text("Before the First Time")
            } footer: {
                Text("0.0.0.0 allows every address, so the API password is all that protects your account. Make it long and don't use it anywhere else.")
            }

            Section {
                TextField("VoIP.ms account e-mail", text: $email)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .email)
                    .submitLabel(.next)
                    .onSubmit { focus = .password }
                SecureField("API password", text: $password)
                    .textContentType(.password)
                    .focused($focus, equals: .password)
                    .submitLabel(.go)
                    .onSubmit(signIn)
            } footer: {
                if let error {
                    Label(error, systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
                } else {
                    Text("Kept in this device's keychain and sent only to voip.ms.")
                }
            }

            Section {
                Button(action: signIn) {
                    HStack(spacing: 8) {
                        if isSigningIn { ProgressView() }
                        Text(isSigningIn ? "Signing In…" : "Sign In").fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(!canSignIn)
            }
        }
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "\(number).circle.fill").foregroundStyle(Style.outgoingBubble)
        }
    }

    private func signIn() {
        guard canSignIn else { return }
        isSigningIn = true
        error = nil
        Task {
            do {
                try await model.signIn(email: email, password: password)
            } catch {
                self.error = error.localizedDescription
            }
            isSigningIn = false
        }
    }
}
