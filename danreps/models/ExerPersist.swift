//
//  ExerPersist.swift
//  danreps
//
//  Created by Daniel Francis on 4/27/25.
//
import Foundation
import DanSwiftLib

/// The one in-memory copy of the workout data, and the only thing that talks to the server.
///
/// Why this exists (review 2026-12-29): reads used to return the built-in default list whenever
/// the server could not be reached or the JSON did not decode, and the next save then wrote that
/// default list over the real history. Saves were also fired as loose tasks, so two quick saves
/// could land out of order, and a refresh could fetch the old copy while a save was still on its
/// way and drop the set just logged. So:
///  - nothing is saved until the server has answered once (data, or "no file yet" for a new user);
///  - a failed read returns the last good copy, never the defaults, once there is one;
///  - reads and writes take turns, and only the newest save is kept;
///  - a save that failed is tried again before the next read, and that read returns the local copy
///    instead of the server's older one.
actor ExerStore {
    static let shared = ExerStore()

    private var user: String?          // whose data `current` is; "" = not signed in (memory only)
    private var current: ExerSet?      // newest copy known: the server's, or newer local changes
    private var loaded = false         // the server has answered for this user
    private var dirty = false          // `current` has changes the server does not have yet
    private var latestSeq = 0          // newest save seen; older ones arriving late are ignored
    private var tail: Task<Void, Never>?
    /// What to tell the user when the data on screen is not safely on the server; nil when it is.
    private(set) var warning: String?

    /// Runs `op` after every operation queued before it has finished.
    private func inTurn<T: Sendable>(_ op: @escaping @Sendable () async -> T) async -> T {
        let prev = tail
        let t = Task { () -> T in
            _ = await prev?.value
            return await op()
        }
        tail = Task { _ = await t.value }
        return await t.value
    }

    private func switchUser(_ u: String) {
        if user == u { return }
        user = u
        current = nil
        loaded = false
        dirty = false
        warning = nil
    }

    func read(userID: String?) async -> ExerSet {
        let u = userID ?? ""
        return await inTurn { await self.doRead(u) }
    }

    private func doRead(_ u: String) async -> ExerSet {
        switchUser(u)
        if u.isEmpty {
            // "Just Play. No Save.": keep one copy for the session, so a refresh doesn't wipe it.
            if current == nil { current = ExerSet.GetDefault() }
            return current!
        }
        if dirty { _ = await flush(u) }
        if dirty, let c = current { return c }   // the server is behind: the local copy is the truth
        do {
            let content = try await ApiService.shared.read(userId: u)
            // A save can arrive while the request is out; its copy is newer than this answer.
            if dirty, let c = current { return c }
            guard let jsonData = content.data(using: .utf8), !jsonData.isEmpty else {
                throw ApiService.ApiError.emptyBody
            }
            var rv = try JSONDecoder().decode(ExerSet.self, from: jsonData)
            if (rv.Version != ExerSet.CurrentVersion) {
                rv.UpdateVersion()
            }
            current = rv
            loaded = true
            warning = nil
            return rv
        } catch ApiService.ApiError.notFound {
            // No file on the server yet: a new user. Start from the defaults and allow saving.
            if dirty, let c = current { return c }
            loaded = true
            warning = nil
            if current == nil { current = ExerSet.GetDefault() }
            return current!
        } catch {
            print("Failed to read/decode JSON: \(error)")
            if let c = current {
                warning = "Can't reach the server. Showing the last copy."
                return c
            }
            warning = "Can't load your workouts (\(error.localizedDescription)). Nothing is saved until they load: pull down to retry."
            return ExerSet.GetDefault()
        }
    }

    /// Returns false when the data did not reach the server.
    func save(_ exerSet: ExerSet, userID: String?, seq: Int) async -> Bool {
        let u = userID ?? ""
        guard user == u else {
            print("Don't save: nothing has been read for this user")
            return false
        }
        if u.isEmpty {
            if seq > latestSeq { latestSeq = seq; current = exerSet }
            return false
        }
        guard loaded else {
            // What is on screen is the default list, not the user's history: writing it would
            // replace the history on the server.
            print("Don't save: the data has not loaded from the server")
            warning = "Not saved: your workouts haven't loaded from the server. Pull down to retry."
            return false
        }
        if seq > latestSeq {
            latestSeq = seq
            current = exerSet
            dirty = true
        }
        return await inTurn { await self.flush(u) }
    }

    private func flush(_ u: String) async -> Bool {
        guard user == u else { return false }
        guard dirty, let snapshot = current else { return true }
        let seq = latestSeq
        do {
            let jsonData = try JSONEncoder().encode(snapshot)
            try await ApiService.shared.write(userId: u, json: String(decoding: jsonData, as: UTF8.self))
            if user == u && latestSeq == seq {
                dirty = false
                warning = nil
            }
            return true
        } catch {
            print("Error saving: \(error)")
            if user == u {
                warning = "Not saved yet (\(error.localizedDescription)). It is retried on the next change or refresh."
            }
            return false
        }
    }
}

struct ExerPersist {
    // Saves are numbered where they are asked for (in order, on the main thread), because the
    // tasks that carry them can start in any order.
    private static let _seqLock = NSLock()
    private static var _seq = 0
    private static func NextSeq() -> Int {
        _seqLock.lock()
        defer { _seqLock.unlock() }
        _seq += 1
        return _seq
    }

    static func Read() async -> ExerSet{
        return await ExerStore.shared.read(userID: IOPAws.getUserID())
    }
    /// Text to show when what is on screen is not safely on the server; nil when all is well.
    static func Warning() async -> String? {
        return await ExerStore.shared.warning
    }
    static func Update(id: UUID, name: String, perSide: Bool, duration: Bool, notes: String, csvGroups: String) async
    {
        // No inner Task here: callers wait for this and then refresh, and used to read the old
        // data because the save had not happened yet.
        var exerSet = await Read()
        let groups = csvGroups
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)

        let index = exerSet.ExerItems.firstIndex(where: { $0.id == id})
        if (index == nil)
        {
            // Backing out of "New Item" without typing a name used to add a blank exercise.
            if (trimmedName.isEmpty) { return }
            let item = ExerItem(Name: trimmedName, Notes: notes, PerSide: perSide, Duration: duration, Groups: groups)
            exerSet.ExerItems.append(item)
        }
        else
        {
            if (!trimmedName.isEmpty) {
                exerSet.ExerItems[index!].Name = trimmedName
            }
            exerSet.ExerItems[index!].PerSide = perSide
            exerSet.ExerItems[index!].Duration = duration
            exerSet.ExerItems[index!].Notes = notes
            exerSet.ExerItems[index!].Groups = groups
        }

        await SaveAsync(exerSet)
    }
    static func ToggleExerciseGroup(exerciseId: UUID, group: String) async {
        var exerSet = await Read()
        exerSet.ToggleExerciseGroup(exerciseId: exerciseId, group: group)
        await SaveAsync(exerSet)
    }
    static func RemoveGroup(_ group: String) async {
        var exerSet = await Read()
        exerSet.RemoveGroup(group)
        await SaveAsync(exerSet)
    }
    static func Remove(id: UUID) async
    {
        var exerSet = await Read()
        exerSet.ExerItems.removeAll(where: { $0.id == id})
        await SaveAsync(exerSet)
    }
    /// Saves in the background. `done` gets the warning to show (nil when the save went through).
    static func SaveSync(_ exerSet: ExerSet, done: (@MainActor (String?) -> Void)? = nil)
    {
        let seq = NextSeq()
        let userID = IOPAws.getUserID()
        Task
        {
            _ = await ExerStore.shared.save(exerSet, userID: userID, seq: seq)
            if let done {
                let warning = await ExerStore.shared.warning
                await done(warning)
            }
        }
    }
    static func SaveAsync(_ exerSet: ExerSet) async
    {
        _ = await ExerStore.shared.save(exerSet, userID: IOPAws.getUserID(), seq: NextSeq())
    }
}
