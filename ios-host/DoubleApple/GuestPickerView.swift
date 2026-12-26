// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// First screen of the iOS host: pick which guest to prepare/run. iOS and iPadOS are
/// not guests here — this app runs on them.
struct GuestPickerView: View {
    @State private var selected: Guest = .mac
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
                    Button("Prepare & Boot \(selected.system)") {
                        // TODO(ios-host): download firmware, run fwprep, start ikernel.
                        // See docs/ios-host-port.md for the port plan and blockers.
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(true)  // enabled once the host bridge lands
                }
                .padding()
            }
        }
    }
}
