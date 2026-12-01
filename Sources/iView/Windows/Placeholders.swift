import SwiftUI

struct ProfilesRootView: View {
    var body: some View {
        ContentUnavailableView("Profiles arrive in a later milestone", systemImage: "person.text.rectangle")
    }
}

struct HistoryRootView: View {
    var body: some View {
        ContentUnavailableView("Session history arrives in a later milestone", systemImage: "clock")
    }
}
