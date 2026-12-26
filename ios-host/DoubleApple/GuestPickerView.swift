// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// First screen of the iOS host: pick which guest to prepare/run. iOS and iPadOS are
/// not guests here — this app runs on them.
struct GuestPickerView: View {
    @State private var selected: Guest = .mac
    @State private var showingSetup = false
    private var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var body: some View {
        NavigationStack {
            List(Guest.allCases) { guest in
                Button {
                    selected = guest
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(guest.name)
                                .font(.headline)
                            Text("\(guest.system) \(guest.versionBuild)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text(guest.isInstalled(documents: documents)
                                 ? "Installed" : "Not installed")
                                .font(.caption)
                                .foregroundStyle(guest.isInstalled(documents: documents)
                                                 ? .green : .secondary)
                        }
                        Spacer()
                        if selected == guest {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                .tint(.primary)
            }
            .navigationTitle("DoubleApple")
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Text("\(selected.name) · \(selected.model)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(selected.isInstalled(documents: documents)
                           ? "Boot \(selected.system)"
                           : "Install \(selected.system)") {
                        showingSetup = true
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
            }
            .sheet(isPresented: $showingSetup) {
                SetupView(guest: selected, documents: documents)
            }
        }
    }
}
