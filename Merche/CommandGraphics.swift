import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

extension CommandDefinition {
    var icon: ImageResource? {
        switch id {
        case "ZEV_PRECONDITIONING_START", "ZEV_PRECONDITIONING_STOP", "ZEV_PRECONDITION_CONFIGURE": .climateControlButton
        case "TEMPERATURE_CONFIGURE": .temperatureSetting
        case "ZEV_PRECONDITION_CONFIGURE_SEATS": .seatVentilation
        case "AUXHEAT_START", "AUXHEAT_STOP", "AUXHEAT_CONFIGURE": .auxiliaryHeating
        case "WEEK_PROFILE_CONFIGURE", "WEEK_PROFILE_CONFIGURE_V2": .departureCalendar
        case "BATTERY_MAX_SOC_CONFIGURE": .chargeStatus
        case "CHARGING_CONFIGURE": .chargingEnergy
        case "BATTERY_CHARGE_PROGRAM_CONFIGURE", "CHARGE_PROGRAM_CONFIGURE": .chargingProgram
        case "CHARGING_CLOCK_TIMER_CONFIGURE": .chargingSchedule
        case "CHARGE_COUPLER_STOP": .chargingCable
        case "HVBATTERY_START_CONDITIONING", "HVBATTERY_STOP_CONDITIONING": .batteryClimate
        case "DOORS_LOCK": .lockControl
        case "DOORS_UNLOCK": .unlockControl
        case "WINDOWS_OPEN": .openWindowControl
        case "WINDOWS_CLOSE": .closeWindowControl
        case "WINDOWS_VENTILATE": .windowVentilation
        case "WINDOWS_MOVE", "WINDOWS_BLIND_MOVE": .windowsControl
        case "SUNROOF_LIFT": .roofVentilation
        case "SUNROOF_OPEN", "SUNROOF_CLOSE", "SUNROOF_MOVE", "SUNROOF_BLIND_MOVE": .sunroof
        case "SIGPOS_START": .carLocation
        case "SPEEDALERT_START", "SPEEDALERT_STOP": .speed
        case "THEFTALARM_START", "THEFTALARM_STOP", "THEFTALARM_SELECT_DAMAGEDETECTION", "THEFTALARM_DESELECT_DAMAGEDETECTION",
             "THEFTALARM_SELECT_INTERIOR", "THEFTALARM_DESELECT_INTERIOR", "THEFTALARM_SELECT_TOW", "THEFTALARM_DESELECT_TOW",
             "CHILDPRESENCEDETECTION_DEACTIVATEALARM": .carAlarm
        case "THEFTALARM_SELECT_PICTURE_TAKING", "THEFTALARM_DESELECT_PICTURE_TAKING", "INTERIOR_MONITORING_TAKE_PICTURE",
             "EXTERIOR_MONITORING_TAKE_PICTURE", "CHILDPRESENCEDETECTION_TAKEPICTURE": .vehicleCamera
        case "ENGINE_START", "ENGINE_STOP": .engineControl
        case "REMOTE_SEAT_BALLET_CONFIGURE": .seats
        case "STAGEMODE_START", "STAGEMODE_STOP": .stageMode
        case "REMOTE_UPDATE_START", "REMOTE_UPDATE_DOWNLOAD", "REMOTE_UPDATE_INSTALLATION": .softwareUpdate
        default: nil
        }
    }

    #if canImport(SwiftUI)
    @ViewBuilder func pictogram(side: CGFloat) -> some View {
        if let icon {
            Image(icon).resizable().scaledToFit().frame(width: side, height: side)
        } else {
            MercedesStar(side: side)
        }
    }
    #endif

    func animations(signaling: String?) -> [CommandAnimation] {
        switch id {
        case "SIGPOS_START":
            switch signaling {
            case "HORN_ONLY": [.horn]
            case "LIGHT_ONLY": [.lights]
            case "LIGHT_AND_HORN": [.lights, .horn]
            default: []
            }
        case "ZEV_PRECONDITIONING_START", "ZEV_PRECONDITIONING_STOP", "AUXHEAT_START", "AUXHEAT_STOP": [.climate]
        case "HVBATTERY_START_CONDITIONING", "HVBATTERY_STOP_CONDITIONING": [.battery]
        case "THEFTALARM_START", "THEFTALARM_STOP": [.alarm]
        case "THEFTALARM_SELECT_INTERIOR", "THEFTALARM_DESELECT_INTERIOR": [.interior]
        case "THEFTALARM_SELECT_TOW", "THEFTALARM_DESELECT_TOW": [.towing]
        case "ENGINE_START", "ENGINE_STOP": [.engine]
        case "REMOTE_UPDATE_START", "REMOTE_UPDATE_DOWNLOAD", "REMOTE_UPDATE_INSTALLATION": [.software]
        default: []
        }
    }
}

enum CommandAnimation: CaseIterable {
    case climate, battery, lights, horn, alarm, interior, towing, engine, software

    var image: ImageResource {
        switch self {
        case .climate: .heaterAnimation
        case .battery: .batteryAnimation
        case .lights: .lightsAnimation
        case .horn: .hornAnimation
        case .alarm: .alarmAnimation
        case .interior: .interiorAnimation
        case .towing: .towingAnimation
        case .engine: .engineAnimation
        case .software: .softwareAnimation
        }
    }

    var duration: TimeInterval {
        switch self {
        case .lights, .horn: 2
        case .software: 121.0 / 60
        case .battery: 74.0 / 25
        default: 3
        }
    }
}

#if canImport(SwiftUI)
// Each sprite sheet holds 48 frames in rows of eight.
struct CommandFrame: View {
    let animation: CommandAnimation
    let side: CGFloat
    let elapsed: TimeInterval

    var body: some View {
        let index = Int(max(0, elapsed) / (animation.duration / 48)) % 48
        Image(animation.image).resizable()
            .frame(width: side * 8, height: side * 6)
            .offset(x: -CGFloat(index % 8) * side, y: -CGFloat(index / 8) * side)
            .frame(width: side, height: side, alignment: .topLeading).clipped()
    }
}

private struct CommandSequence: View {
    let animation: CommandAnimation
    let side: CGFloat
    @State private var start = Date()

    var body: some View {
        let step = animation.duration / 48
        TimelineView(.periodic(from: start, by: step)) { context in
            CommandFrame(animation: animation, side: side, elapsed: context.date.timeIntervalSince(start))
        }
    }
}

struct CommandActivity: View {
    let activity: VehicleControls.Activity
    let compact: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            if activity.pending {
                HStack(spacing: 4) {
                    if !reduceMotion && activity.transmitted && !activity.animations.isEmpty {
                        ForEach(activity.animations, id: \.self) { animation in
                            CommandSequence(animation: animation, side: compact ? 22 : 36)
                        }
                    } else if reduceMotion {
                        activity.control.pictogram(side: 22)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }.accessibilityHidden(true).id(activity.request)
            }
            if compact {
                Text(activity.name + " · " + activity.text).font(.caption)
            } else {
                VStack(alignment: .leading) {
                    Text(activity.name).font(.headline)
                    Text(activity.text)
                }
            }
        }.accessibilityElement(children: .combine)
    }
}
#endif
