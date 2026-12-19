import SwiftUI

struct ServicePresentation {
    let iconName: String
    let color: Color
}

extension ServiceKind {
    var presentation: ServicePresentation {
        switch self {
        case .browserHistory: .init(iconName: "safari.fill", color: .blue.mix(with: .cyan, by: 0.3))
        case .calendar: .init(iconName: "calendar", color: .red)
        case .callHistory: .init(iconName: "phone.fill", color: .green.mix(with: .black, by: 0.2))
        case .capture: .init(iconName: "camera.on.rectangle.fill", color: .gray.mix(with: .black, by: 0.7))
        case .contacts: .init(iconName: "person.crop.square.filled.and.at.rectangle.fill", color: .brown)
        case .location: .init(iconName: "location.fill", color: .blue)
        case .maps: .init(iconName: "mappin.and.ellipse", color: .purple)
        case .messages: .init(iconName: "message.fill", color: .green)
        case .notes: .init(iconName: "note.text", color: .yellow.mix(with: .orange, by: 0.4))
        case .notifications: .init(iconName: "bell.badge.fill", color: .red.mix(with: .orange, by: 0.3))
        case .photos: .init(iconName: "photo.on.rectangle.angled", color: .yellow)
        case .reminders: .init(iconName: "list.bullet", color: .orange)
        case .screenTime: .init(iconName: "hourglass", color: .indigo.mix(with: .blue, by: 0.4))
        case .shortcuts: .init(iconName: "square.2.layers.3d", color: .indigo)
        case .utilities: .init(iconName: "wrench.and.screwdriver.fill", color: .teal)
        case .weather: .init(iconName: "cloud.sun.fill", color: .cyan)
        }
    }
}

extension ServiceSwitch {
    var presentation: ServicePresentation { entry.kind.presentation }
}
