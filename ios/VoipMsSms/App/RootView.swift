import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if Demo.isOn, DemoScreen.name == "signIn" {
                SignInView()
            } else {
                switch model.screen {
                case .loading:
                    ProgressView("Loading…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .signedOut:
                    SignInView()
                case .ready:
                    ConversationsView()
                case .failed(let reason):
                    ContentUnavailableView {
                        Label("Couldn't Open Your Messages", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(reason)
                    } actions: {
                        Button("Try Again") { Task { await model.scenePhaseChanged(to: .active) } }
                    }
                }
            }
        }
        .modifier(ModelAlert())
    }
}

/// Shows `model.alert`. Sheets need their own, because an alert can't appear underneath one.
struct ModelAlert: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.alert("Something Went Wrong", isPresented: Binding { model.alert != nil } set: { if !$0 { model.alert = nil } }) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alert ?? "")
        }
    }
}
