//
//  SetItem.swift
//  danreps
//
//  Created by Daniel Francis on 1/22/26.
//
import Foundation
import DanSwiftLib

struct SetItem : Codable, Hashable
{
    var Weight: Int?
    var Reps: Int?
    var Span: Float?
    var Units: String?
    var Timestamp: Date
    static func defaultItem(isDuration: Bool) -> SetItem {
        if (isDuration) {
            return SetItem(Weight: nil, Reps: nil, Span: 0, Units: "Yards", Timestamp: Date.distantPast)
        } else {
            return SetItem(Weight: 0, Reps: 0, Span: nil, Units: nil, Timestamp: Date.distantPast)
        }
    }
    static var UnitStrings:[String] {
        return ["Yards", "Miles", "Meters", "KM", "Mins", "Hours"]
    }
    var UnitsEnum: UnitEnum {
        // The picker stores "Yards", "Miles", "Meters", "KM" (UnitStrings). This used to match
        // only lowercase names, so every unit came out .NA and was compared as if it were meters.
        switch (Units ?? "").lowercased() {
        case "yards":
            return .Yards
        case "meters":
            return .Meters
        case "miles":
            return .Miles
        case "km", "kilometers":
            return .Kilometers
        default:
            return .NA
        }
    }
    // return span in meters
    var StandardSpan: Float {
        let span = Span ?? 0.0
        if (!isDuration()) {
            return 0.0
        } else {
            if (UnitsEnum == .Yards) {
                return span * 0.9144
            }
            else if (UnitsEnum == .Miles) {
                return span * 1609.344
            }
            else if (UnitsEnum == .Kilometers) {
                return span * 1000
            }
            else {  //if (UnitsEnum == .Meters) {
                return span
            }
        }
    }
    // No force unwraps here: an exercise switched between weight and duration has both kinds of
    // set in its history (and a set can have neither), and `Reps!` crashed the list on every launch.
    func isGreaterThan(_ other: SetItem) -> Bool {
        if (isDuration()) {
            return (StandardSpan >= other.StandardSpan)
        } else {
            return ((Reps ?? 0) >= (other.Reps ?? 0) && (Weight ?? 0) >= (other.Weight ?? 0))
        }
    }
    static func getCsvHeader() -> String {
        return "Time,Item,Weight(lbs),Reps,Span,Units"
    }
    func getCsv(itemName: String) -> String {
        let weightStr = Weight == nil ? "" : String(Weight!)
        let repsStr = Reps == nil ? "" : String(Reps!)
        let spanStr = Span == nil ? "" : String(format: "%g", Span!)
        let unitsStr = Units ?? ""
        return "\(Timestamp),\(itemName),\(weightStr),\(repsStr),\(spanStr),\(unitsStr)"
    }
    func getJournalString(itemName: String) -> String {
        let timeStr = (Timestamp.shortTime)
        if (isDuration()) {
            let spanStr = String(format: "%g", Span ?? 0.0)
            let unitsStr = Units ?? "-"
            return "\(timeStr) Crushed \(itemName) @\(spanStr)\(unitsStr)"
        } else {
            let weightStr = String(Weight ?? 0)
            let repsStr = String(Reps ?? 0)
            return "\(timeStr) Crushed \(itemName) @\(weightStr)lbs x \(repsStr)"
        }
    }
    func isDuration() -> Bool {
        return (Span != nil)
    }
    func totalWeight() -> Int {
        if (isDuration()) {
            return 0
        } else {
            return (Weight ?? 0) * (Reps ?? 0)
        }
    }
    enum CodingKeys: String, CodingKey {
        case Weight
        case Reps
        case Span
        case Units
        case Timestamp
    }
}

enum UnitEnum {
    case NA
    case Yards
    case Meters
    case Miles
    case Kilometers
}
