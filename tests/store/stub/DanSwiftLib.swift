import Foundation
public class IOPAws {
    nonisolated(unsafe) public static var testUser: String? = nil
    public static func getUserID() -> String? { return testUser }
}
public extension Date {
    var dateOnly: Date { Calendar.current.startOfDay(for: self) }
    var shortTime: String { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f.string(from: self) }
}
