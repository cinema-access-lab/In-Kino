// SPDX-License-Identifier: Apache-2.0
import SwiftUI

/// Start screen: the app name, a menu, and three destinations near the bottom.
struct HomeView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Page(title: "") {
            Spacer(minLength: Theme.gap)
            VStack(spacing: Theme.gap) {
                Text(verbatim: "In-Kino")
                    .scaledFont(36, .bold)
                    .foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
                Rectangle().fill(Theme.accent).frame(width: 40, height: 3)
                Text(tr("app_tagline"))
                    .scaledFont(17)
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            Spacer(minLength: Theme.sectionGap)
            Spacer()
            Button(tr("home_my_films")) { model.path.append(.library) }
                .buttonStyle(.primary)
            Button(tr("home_online_catalogue")) { model.path.append(.catalog) }
                .buttonStyle(.secondary)
            Button(tr("home_manual_player")) { model.path.append(.manualSetup) }
                .buttonStyle(.secondary)
            Text(tr("version_label", Bundle.main.appVersion))
                .scaledFont(13)
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity)
        }
        .toolbar {
            Menu {
                Button(tr("menu_settings")) { model.path.append(.settings) }
                Button(tr("menu_about")) { model.path.append(.about) }
            } label: {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(Theme.text)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel(tr("menu"))
        }
    }
}
