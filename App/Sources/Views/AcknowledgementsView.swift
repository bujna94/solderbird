import SwiftUI

/// Licenses of the code and data the app is built on.
struct AcknowledgementsView: View {
    private struct Entry: Identifiable {
        let id: String
        let what: String
        let license: String
        let link: String
    }

    private let entries = [
        Entry(id: "Solderbird", what: "This app. Free software: you can redistribute it and/or modify it under the terms of the GNU General Public License, version 3 or later. It comes with no warranty.", license: "GPL-3.0-or-later", link: "https://www.gnu.org/licenses/gpl-3.0.html"),
        Entry(id: "KiCad libraries", what: "Footprints, symbols and 3D models in the parts library come from the KiCad libraries by the KiCad Libraries Team and contributors, converted for this app.", license: "CC-BY-SA 4.0 with the KiCad library exception", link: "https://gitlab.com/kicad/libraries"),
        Entry(id: "Clipper2", what: "Polygon clipping and offsetting, by Angus Johnson.", license: "Boost Software License 1.0", link: "https://github.com/AngusJohnson/Clipper2"),
        Entry(id: "earcut", what: "The polygon triangulation algorithm used for the 3D board, ported from Mapbox's earcut.", license: "ISC License", link: "https://github.com/mapbox/earcut"),
        Entry(id: "Hershey fonts", what: "Stroke font for silkscreen text, by Dr. A. V. Hershey (U.S. National Bureau of Standards).", license: "Public domain", link: "https://paulbourke.net/dataformats/hershey/"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.large) {
                Text("Acknowledgements").font(.largeTitle.weight(.semibold))
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.id).font(.headline)
                        Text(entry.what).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Text(entry.license).foregroundStyle(.secondary)
                            if let url = URL(string: entry.link) {
                                Link(entry.link, destination: url)
                            }
                        }
                        .font(.callout)
                    }
                }
                Text("Full license texts are in the LICENSE file and in the parts library's ATTRIBUTION.md, both in the source repository and inside the app bundle.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(32)
            .frame(maxWidth: 620, alignment: .leading)
        }
        .frame(minWidth: 520, minHeight: 480)
    }
}
