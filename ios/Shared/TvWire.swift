import Foundation

/// What the iPhone and the Apple TV say to each other (compiled into both apps).
///
/// A message is a small JSON head and, for a dump or a save, its bytes:
///   4 bytes: length of the head (big endian) | the head | "bytes" bytes.
///
/// The Tama is in one place at a time. The iPhone lends a game to the TV with a lease (a name for
/// this one stay); saves come back under that lease, numbered, and the last one is marked final.
///
///   TV -> iPhone   holds {holds: [{id, lease}]}         first thing on every connection
///                  take  {id, rev}                      play this one here (rev: the dump the TV has)
///                  save  {id, lease, n, final} + bytes  the game as it is now
///   iPhone -> TV   games {games: [{id, name, last}]}    what was started on the iPhone
///                  dump  {id, rev} + bytes              the ROM, when the TV does not have it
///                  give  {id, name, lease, key, care, rev} + bytes   the game is yours, with its save
///                  refuse {id, why}
///                  saved {id, lease, n, final}          save n is safe on the iPhone
///                  recall {id, lease}                   it is wanted back
struct TvMessage {
  var head: [String: Any]
  var body: Data?

  init(_ type: String, _ fields: [String: Any] = [:], body: Data? = nil) {
    head = fields
    head["t"] = type
    self.body = body
  }

  init(head: [String: Any], body: Data?) {
    self.head = head
    self.body = body
  }

  var type: String { head["t"] as? String ?? "" }
  func string(_ k: String) -> String? { head[k] as? String }
  func int(_ k: String) -> Int? { (head[k] as? NSNumber)?.intValue }
  func bool(_ k: String) -> Bool { (head[k] as? NSNumber)?.boolValue ?? (head[k] as? Bool) ?? false }

  func encoded() -> Data? {
    var h = head
    h["bytes"] = body?.count ?? 0
    guard JSONSerialization.isValidJSONObject(h), let j = try? JSONSerialization.data(withJSONObject: h), j.count <= TvReader.maxHead else { return nil }
    var out = Data(capacity: 4 + j.count + (body?.count ?? 0))
    let n = UInt32(j.count)
    out.append(contentsOf: [UInt8(n >> 24 & 255), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)])
    out.append(j)
    if let b = body { out.append(b) }
    return out
  }
}

/// Puts the pieces the network delivers back together into messages.
final class TvReader {
  static let maxHead = 256 * 1024
  static let maxBody = 64 * 1024 * 1024

  enum Fault: Error { case garbled }

  private var buffer = Data()
  private var head: [String: Any]?
  private var need = 0

  /// The messages completed by these bytes. Throws when the stream makes no sense (the
  /// connection is then closed and made anew).
  func feed(_ d: Data) throws -> [TvMessage] {
    buffer.append(d)
    var out: [TvMessage] = []
    while true {
      if let h = head {
        guard buffer.count >= need else { return out }
        let body = need > 0 ? Data(buffer.prefix(need)) : nil
        buffer = Data(buffer.dropFirst(need))
        head = nil
        out.append(TvMessage(head: h, body: body))
        continue
      }
      guard buffer.count >= 4 else { return out }
      let b = [UInt8](buffer.prefix(4))
      let n = Int(b[0]) << 24 | Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
      guard n > 1, n <= TvReader.maxHead else { throw Fault.garbled }
      guard buffer.count >= 4 + n else { return out }
      let j = Data(buffer.dropFirst(4).prefix(n))
      buffer = Data(buffer.dropFirst(4 + n))
      guard let h = (try? JSONSerialization.jsonObject(with: j)) as? [String: Any] else { throw Fault.garbled }
      need = (h["bytes"] as? NSNumber)?.intValue ?? 0
      guard need >= 0, need <= TvReader.maxBody else { throw Fault.garbled }
      head = h
    }
  }
}

/// What the code on the TV says: which TV it is, its key for the encrypted connection, and where
/// it listens (its Bonjour name is found again later, the address is tried when that fails).
struct TvPairing: Equatable {
  static let scheme = "tamatools"
  static let service = "_tamatv._tcp"
  static let port: UInt16 = 47147

  var id: String
  var key: Data
  var host: String
  var port: UInt16

  var serviceName: String { "Tama-" + id }

  static func fresh() -> TvPairing {
    var g = SystemRandomNumberGenerator()
    let key = Data((0..<32).map { _ in UInt8.random(in: 0...255, using: &g) })
    let id = (0..<4).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
    return TvPairing(id: id, key: key, host: "", port: TvPairing.port)
  }

  var url: URL? {
    var c = URLComponents()
    c.scheme = TvPairing.scheme
    c.host = "tv"
    c.queryItems = [
      URLQueryItem(name: "id", value: id),
      URLQueryItem(name: "k", value: TvPairing.text(key)),
      URLQueryItem(name: "h", value: host),
      URLQueryItem(name: "p", value: String(port)),
    ]
    return c.url
  }

  init(id: String, key: Data, host: String, port: UInt16) {
    self.id = id
    self.key = key
    self.host = host
    self.port = port
  }

  init?(url: URL) {
    guard url.scheme?.lowercased() == TvPairing.scheme, url.host == "tv",
          let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
    func v(_ n: String) -> String? { q.first { $0.name == n }?.value }
    guard let id = v("id"), id.count == 8, id.allSatisfy({ $0.isHexDigit }),
          let key = v("k").flatMap(TvPairing.data), key.count == 32 else { return nil }
    self.init(id: id, key: key, host: v("h") ?? "", port: v("p").flatMap { UInt16($0) } ?? TvPairing.port)
  }

  // base64 without the characters a link does not carry
  static func text(_ d: Data) -> String {
    d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
  }

  static func data(_ s: String) -> Data? {
    var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while t.count % 4 != 0 { t += "=" }
    return Data(base64Encoded: t)
  }
}

/// A Paradise save file read just far enough to know that it is whole.
enum TvSave {
  /// The file is a complete save: its header, its registers and every page to the last byte.
  static func whole(_ d: Data) -> Bool {
    let b = [UInt8](d)
    guard b.count >= 40, b[0..<8].elementsEqual("TAMASAVE".utf8) else { return false }
    func word(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24 }
    guard word(8) == 3 else { return false }
    var i = 36 + word(32) * 8
    guard i + 4 <= b.count else { return false }
    let pages = word(i)
    i += 4
    guard pages > 0 else { return false }
    for _ in 0..<pages {
      guard i + 8 <= b.count else { return false }
      i += 8 + word(i + 4)
      guard i <= b.count else { return false }
    }
    return i == b.count
  }

  /// When the save was written, in seconds since 1970 (the file says so itself).
  static func time(_ d: Data) -> UInt64 {
    guard d.count >= 20 else { return 0 }
    return [UInt8](d.dropFirst(12).prefix(8)).enumerated().reduce(0) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
  }
}
