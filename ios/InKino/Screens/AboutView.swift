// SPDX-License-Identifier: Apache-2.0
import SwiftUI

struct AboutView: View {
    private static let source = URL(string: "https://github.com/cinema-access-lab")!

    var body: some View {
        Page(title: tr("about_title")) {
            Text(tr("about_what")).bodyText()
            Text(tr("version_label", Bundle.main.appVersion)).caption()
            Text(tr("about_prototype")).caption()
            SectionHeading(tr("about_license_heading"))
            Text(tr("about_license")).bodyText()
            Link(destination: Self.source) {
                Text(tr("about_source", Self.source.absoluteString))
                    .scaledFont(17)
                    .underline()
                    .foregroundStyle(Theme.accent)
                    .multilineTextAlignment(.leading)
                    .frame(minHeight: 44)
            }
            SectionHeading(tr("about_demo_heading"))
            Text(tr("about_demo")).caption()
        }
    }
}
