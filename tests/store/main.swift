import Foundation
import DanSwiftLib

nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if ok { print("  ok   \(what)") } else { failures += 1; print("  FAIL \(what) (line \(line))") }
}
func encode(_ s: ExerSet) -> String { String(decoding: try! JSONEncoder().encode(s), as: UTF8.self) }
func decode(_ s: String?) -> ExerSet? { s.flatMap { try? JSONDecoder().decode(ExerSet.self, from: Data($0.utf8)) } }
func setCount(_ s: ExerSet?) -> Int { s?.ExerItems.reduce(0) { $0 + ($1.Sets?.count ?? 0) } ?? -1 }
func history() -> ExerSet {
    var h = ExerSet(ExerItems: [ExerItem(Name: "Real Bench", Notes: "", PerSide: false), ExerItem(Name: "Real Squat", Notes: "", PerSide: false)])
    let d = Date().addingTimeInterval(-86400 * 3)
    for i in 0..<5 { h.ExerItems[0].Sets?.append(SetItem(Weight: 100 + i, Reps: 10, Timestamp: d.addingTimeInterval(Double(i)))) }
    return h
}
func sleepMs(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
let api = ApiService.shared
let today = Date().dateOnly

print("1. A read that fails must not lead to the history being replaced")
IOPAws.testUser = "u1"
api.setStored("u1", encode(history()))
api.failReads = true
var s = await ExerPersist.Read()
check(s.ExerItems.first?.Name != "Real Bench", "failed read gives the default list")
check(await ExerPersist.Warning() != nil, "a warning is set")
s.Crush(id: s.ExerItems[0].id, date: today, set: SetItem(Weight: 50, Reps: 10, Timestamp: Date()))
await ExerPersist.SaveAsync(s)
check(setCount(decode(api.stored("u1"))) == 5 && api.writes == 0, "save is refused; server still has the 5 real sets")
await ExerPersist.Update(id: UUID(), name: "New thing", perSide: false, duration: false, notes: "", csvGroups: "")
await ExerPersist.Remove(id: s.ExerItems[0].id)
await ExerPersist.RemoveGroup("x")
check(setCount(decode(api.stored("u1"))) == 5 && api.writes == 0, "Update/Remove/RemoveGroup are refused too")
api.failReads = false
s = await ExerPersist.Read()
check(s.ExerItems.first?.Name == "Real Bench" && setCount(s) == 5, "read works again: real history")
check(await ExerPersist.Warning() == nil, "warning cleared")

print("2. Saves land in order, and a read right behind them sees the newest")
api.setWriteDelays([300, 0, 0])
for i in 1...3 {
    s.Crush(id: s.ExerItems[0].id, date: today, set: SetItem(Weight: 200 + i, Reps: 5, Timestamp: Date()))
    ExerPersist.SaveSync(s)
}
let r = await ExerPersist.Read()
check(setCount(r) == 8, "read after 3 quick saves has all 8 sets (got \(setCount(r)))")
await sleepMs(500)
check(setCount(decode(api.stored("u1"))) == 8, "server has all 8 sets (got \(setCount(decode(api.stored("u1")))))")

print("3. A save that fails is kept and retried; a refresh does not revert it")
api.failWrites = true
s = r
s.Crush(id: s.ExerItems[1].id, date: today, set: SetItem(Weight: 300, Reps: 3, Timestamp: Date()))
await ExerPersist.SaveAsync(s)
check(setCount(decode(api.stored("u1"))) == 8, "server unchanged while offline")
check(await ExerPersist.Warning() != nil, "warning says not saved")
var again = await ExerPersist.Read()
check(setCount(again) == 9, "refresh while offline keeps the local set (got \(setCount(again)))")
api.failReads = true
again = await ExerPersist.Read()
check(setCount(again) == 9, "refresh with reads failing too still keeps it")
api.failReads = false
api.failWrites = false
again = await ExerPersist.Read()
check(setCount(again) == 9 && setCount(decode(api.stored("u1"))) == 9, "back online: refresh sends it, server has 9")
check(await ExerPersist.Warning() == nil, "warning cleared")

print("4. After a good load, a failed read returns the last good copy")
api.failReads = true
again = await ExerPersist.Read()
check(setCount(again) == 9 && again.ExerItems.first?.Name == "Real Bench", "last good copy, not defaults")
await ExerPersist.ToggleExerciseGroup(exerciseId: again.ExerItems[0].id, group: "Push")
check(decode(api.stored("u1"))?.ExerItems[0].Groups == ["Push"] && setCount(decode(api.stored("u1"))) == 9, "an edit made then keeps the history")
api.failReads = false

print("5. A save that arrives while a read is out is not overwritten by that read")
api.setReadDelay(300)
async let slow = ExerPersist.Read()
await sleepMs(100)
s = again
s.Crush(id: s.ExerItems[0].id, date: today, set: SetItem(Weight: 400, Reps: 1, Timestamp: Date()))
ExerPersist.SaveSync(s)
let slowResult = await slow
api.setReadDelay(0)
check(setCount(slowResult) == 10, "the slow read returns the newer local copy (got \(setCount(slowResult)))")
let after = await ExerPersist.Read()
check(setCount(after) == 10 && setCount(decode(api.stored("u1"))) == 10, "and the server gets it")

print("6. New user, and switching users")
IOPAws.testUser = "u2"
var n = await ExerPersist.Read()
check(n.ExerItems.count == 7 && setCount(n) == 0, "new user starts from the defaults")
let firstId = n.ExerItems[0].id
check((await ExerPersist.Read()).ExerItems[0].id == firstId, "and keeps the same default items between reads")
n.Crush(id: firstId, date: today, set: SetItem(Weight: 10, Reps: 10, Timestamp: Date()))
await ExerPersist.SaveAsync(n)
check(setCount(decode(api.stored("u2"))) == 1, "new user's first save is stored")
check(setCount(decode(api.stored("u1"))) == 10, "the other user's data is untouched")
IOPAws.testUser = "u1"
await ExerPersist.SaveAsync(n)   // a stale save for the wrong user, before any read
check(setCount(decode(api.stored("u1"))) == 10, "a save before this user's data is read is refused")
check(setCount(await ExerPersist.Read()) == 10, "u1 reads u1's data")

print("7. Not signed in: kept in memory, nothing sent")
IOPAws.testUser = nil
let w0 = api.writes
var p = await ExerPersist.Read()
p.Crush(id: p.ExerItems[0].id, date: today, set: SetItem(Weight: 10, Reps: 10, Timestamp: Date()))
await ExerPersist.SaveAsync(p)
check(setCount(await ExerPersist.Read()) == 1 && api.writes == w0, "set survives a refresh; no writes")

print("8. Exercise edits")
IOPAws.testUser = "u1"
var e = await ExerPersist.Read()
let before = e.ExerItems.count
await ExerPersist.Update(id: UUID(), name: "   ", perSide: false, duration: false, notes: "", csvGroups: "")
check((await ExerPersist.Read()).ExerItems.count == before, "blank new item is not added")
await ExerPersist.Update(id: UUID(), name: " Rows ", perSide: true, duration: false, notes: "n", csvGroups: "Pull, ,Back")
e = await ExerPersist.Read()
check(e.ExerItems.last?.Name == "Rows" && e.ExerItems.last?.Groups == ["Pull", "Back"], "new item added, name trimmed, empty group dropped")
await ExerPersist.Update(id: e.ExerItems[0].id, name: "", perSide: false, duration: true, notes: "", csvGroups: "")
e = await ExerPersist.Read()
check(e.ExerItems[0].Name == "Real Bench" && e.ExerItems[0].Duration == true, "blank name keeps the old name")

print("9. Mixed and empty sets do not crash; units; undo; past-day time")
var item = e.ExerItems[0]   // now a duration item with weight sets
item.Sets?.append(SetItem(Span: 500, Units: "Yards", Timestamp: Date()))
item.Sets?.append(SetItem(Timestamp: Date()))
_ = item.GetStreak()
item.Duration = false
_ = item.GetStreak()
check(SetItem(Timestamp: Date()).totalWeight() == 0, "a set with nothing in it weighs 0")
check(SetItem(Span: 1, Units: "Miles", Timestamp: Date()).isGreaterThan(SetItem(Span: 1700, Units: "Yards", Timestamp: Date())), "1 mile beats 1700 yards")
check(!SetItem(Span: 1, Units: "KM", Timestamp: Date()).isGreaterThan(SetItem(Span: 1, Units: "Miles", Timestamp: Date())), "1 km does not beat 1 mile")
var u = ExerSet(ExerItems: [ExerItem(Name: "A", Notes: "", PerSide: false)])
let past = Calendar.current.date(byAdding: .day, value: -2, to: today)!
for _ in 0..<3 { u.Crush(id: u.ExerItems[0].id, date: past, set: SetItem(Weight: 50, Reps: 10, Timestamp: Date())) }
u.RemoveLast(date: past)
check(u.ExerItems[0].Sets?.count == 2, "Undo on an earlier day removes one set of three (left \(u.ExerItems[0].Sets?.count ?? -1))")
check(u.ExerItems[0].Sets?.allSatisfy { $0.Timestamp.dateOnly == past } == true, "past-day sets stay on that day")
var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/New_York")!
let dstDay = cal.date(from: DateComponents(year: 2026, month: 3, day: 8))!
if TimeZone.current.identifier == "America/New_York" {
    u.Crush(id: u.ExerItems[0].id, date: dstDay, set: SetItem(Weight: 50, Reps: 10, Timestamp: Date()))
    check(u.ExerItems[0].Sets?.last?.Timestamp.dateOnly == dstDay, "a set logged for the clocks-forward day stays on that day")
}

print(failures == 0 ? "\nALL PASSED" : "\n\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
