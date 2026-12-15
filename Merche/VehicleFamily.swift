#if canImport(SwiftUI)
import SwiftUI
#endif

enum VehicleFamily: CaseIterable {
    case mercedes, eq, amg, maybach

    init(_ vehicle: Vehicle) {
        let fields = vehicle.fields
        // The AMG Line trim alone does not identify a Mercedes-AMG model.
        let names = [fields["brand"]?.text, fields["carline"]?.text, fields["model"]?.text, vehicle.model.description]
        let words = names.compactMap { $0?.uppercased() }
            .map { $0.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) }
        if words.contains(where: { $0.contains("MAYBACH") }) {
            self = .maybach
        } else if words.contains(where: { name in
            name.enumerated().contains { i, word in
                word == "AMG" && name.dropFirst(i + 1).first != "LINE"
            }
        }) {
            self = .amg
        } else if words.joined().contains(where: { word in
            let model = word.prefix(while: { $0.isLetter })
            return ["EQ", "EQA", "EQB", "EQC", "EQE", "EQS", "EQV", "EQT"].contains(String(model))
        }) {
            self = .eq
        } else {
            self = .mercedes
        }
    }

    var background: ImageResource {
        switch self {
        case .mercedes: .mercedesBackground
        case .eq: .eqBackground
        case .amg: .amgBackground
        case .maybach: .maybachBackground
        }
    }
}

#if canImport(SwiftUI)
struct FamilyBackground: View {
    let vehicle: Vehicle
    var body: some View {
        GeometryReader { area in
            Image(VehicleFamily(vehicle).background)
                .resizable().scaledToFill()
                .frame(width: area.size.width, height: area.size.height)
                .clipped()
        }
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}
#endif
