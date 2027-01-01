// SPDX-License-Identifier: MPL-2.0
// SYNC-023: the Kinolune+ account and the cloud sync of the app: one of each,
// what the screens ask (``Entitlements``) and when the app comes and goes.
import SwiftUI

struct PlusScope: ViewModifier {
    @MainActor
    final class Models: ObservableObject {
        let account: AccountModel
        let cloud: CloudSync
        /// SUB-053: our relay to the own servers.
        let away: HomeAway

        init() {
            account = .ofApp()
            cloud = CloudSync(account: account)
            // After the cloud: it hears of the account through it.
            away = HomeAway(account: account)
        }
    }

    let models: Models
    @ObservedObject var account: AccountModel
    let setup: SetupModel
    @Environment(\.scenePhase) private var scenePhase
    /// Between the background and the front there may be `.inactive`.
    @State private var wasHidden = false

    func body(content: Content) -> some View {
        content
            .environmentObject(account)
            .environmentObject(models.cloud)
            .environmentObject(models.away)
            .environment(\.entitlements, account.entitlements)
            .task {
                setup.onCloudPending = { [cloud = models.cloud] in cloud.changed() }
                setup.onFamilyChanged = { [cloud = models.cloud] in cloud.familyChanged() }
                await account.start()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    wasHidden = true
                    models.cloud.hide()
                    models.away.hide()
                }
                if phase == .active, wasHidden {
                    wasHidden = false
                    models.cloud.resume()
                    models.away.resume()
                }
            }
    }
}
