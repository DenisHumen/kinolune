// SPDX-License-Identifier: MPL-2.0
// SYNC-023: the Kinolune+ account and the cloud sync of the app: one of each,
// what the screens ask (``Entitlements``) and when the app comes and goes.
import SwiftUI

struct PlusScope: ViewModifier {
    @MainActor
    final class Models: ObservableObject {
        let account: AccountModel
        let cloud: CloudSync

        init() {
            account = .ofApp()
            cloud = CloudSync(account: account)
        }
    }

    let models: Models
    @ObservedObject var account: AccountModel
    let setup: SetupModel
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .environmentObject(account)
            .environmentObject(models.cloud)
            .environment(\.entitlements, account.entitlements)
            .task {
                setup.onCloudPending = { [cloud = models.cloud] in cloud.changed() }
                setup.onFamilyChanged = { [cloud = models.cloud] in cloud.familyChanged() }
                await account.start()
            }
            .onChange(of: scenePhase) { old, phase in
                if phase == .background { models.cloud.hide() }
                if phase == .active, old == .background { models.cloud.resume() }
            }
    }
}
