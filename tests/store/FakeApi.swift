import Foundation
// Stands in for services/ApiService.swift: a "server" in memory that can be told to fail or be slow.
final class ApiService: @unchecked Sendable {
    static let shared = ApiService()
    private let lock = NSLock()
    private var _stored: [String: String] = [:]
    private var _failReads = false, _failWrites = false
    private var _writeDelaysMs: [UInt64] = []
    private var _readDelayMs: UInt64 = 0
    private var _writes = 0
    func stored(_ u: String) -> String? { lock.lock(); defer { lock.unlock() }; return _stored[u] }
    func setStored(_ u: String, _ s: String?) { lock.lock(); _stored[u] = s; lock.unlock() }
    var failReads: Bool { get { lock.lock(); defer { lock.unlock() }; return _failReads } set { lock.lock(); _failReads = newValue; lock.unlock() } }
    var failWrites: Bool { get { lock.lock(); defer { lock.unlock() }; return _failWrites } set { lock.lock(); _failWrites = newValue; lock.unlock() } }
    var writes: Int { lock.lock(); defer { lock.unlock() }; return _writes }
    func setWriteDelays(_ d: [UInt64]) { lock.lock(); _writeDelaysMs = d; lock.unlock() }
    func setReadDelay(_ d: UInt64) { lock.lock(); _readDelayMs = d; lock.unlock() }

    func read(userId: String) async throws -> String {
        lock.lock(); let d = _readDelayMs; lock.unlock()
        // The server answers with what it had when the request arrived.
        lock.lock(); let fail = _failReads; let s = _stored[userId]; lock.unlock()
        if d > 0 { try? await Task.sleep(nanoseconds: d * 1_000_000) }
        if fail { throw ApiError.httpError(statusCode: 500) }
        guard let s else { throw ApiError.notFound }
        return s
    }
    func write(userId: String, json: String) async throws {
        lock.lock(); let d = _writeDelaysMs.isEmpty ? 0 : _writeDelaysMs.removeFirst(); lock.unlock()
        if d > 0 { try? await Task.sleep(nanoseconds: d * 1_000_000) }
        lock.lock(); defer { lock.unlock() }
        if _failWrites { throw ApiError.httpError(statusCode: 503) }
        _stored[userId] = json
        _writes += 1
    }
    enum ApiError: Error { case httpError(statusCode: Int), notFound, emptyBody, badURL, badResponse }
}
