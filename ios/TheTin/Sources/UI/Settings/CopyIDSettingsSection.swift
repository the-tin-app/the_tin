import SwiftUI

/// Settings → Card labels → Copy IDs. Off by default (COPIES.md §4).
struct CopyIDSettingsSection: View {
    @AppStorage(CopyPublishing.idsEnabledKey) private var enabled = false

    var body: some View {
        Section {
            Toggle("Copy IDs on labels", isOn: $enabled)
        } footer: {
            Text("Gives each single card an ID like TT-7K3M-Q9XD the first time you print its label, so the sticker says it is THIS card. The condition on the label is marked as your own opinion. IDs stay on your phone unless you publish a card's record from its edit screen.")
        }
    }
}
