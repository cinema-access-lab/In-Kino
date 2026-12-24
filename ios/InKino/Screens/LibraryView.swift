// SPDX-License-Identifier: Apache-2.0
import InKinoCore
import SwiftUI

/// The films on this phone. They play without a network connection.
struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var films: [InstalledFilm] = []

    var body: some View {
        Page(title: tr("home_my_films")) {
            Text(tr("library_intro")).caption()
            ForEach(films) { film in
                Button {
                    model.open(film)
                } label: {
                    FilmRow(
                        title: film.title, detail: film.label, status: tr("status_open"),
                        isHighlighted: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("library_row_description", film.title, film.label))
            }
            if films.isEmpty { EmptyMessage(text: tr("library_empty")) }
        }
        .onAppear { films = model.library.films() }
    }
}
