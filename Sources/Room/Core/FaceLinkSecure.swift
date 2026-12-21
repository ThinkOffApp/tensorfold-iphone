// Group mode's link, encrypted: what one connection says before and around the FaceLinkWire messages. No sockets here,
// only lines in and lines out, so it runs in tests. The Android app's FaceLinkSecure.java is the same, byte for byte.
//
// 1. Both phones open with one clear line: {"v":2,"sid","pub","n","g","pair"}. `pub` is a P-256 key made for this
//    connection, `n` 16 random bytes, `g` a proof of the group key that only a phone with the same key can check.
//    The phone with the smaller `pub` is A, the other B. T = pubA nA pubB nB.
// 2. Same group key K: keys = HKDF-SHA256(ikm: ECDH + K, salt: SHA256(T), info: "lf-f2f v2 group"), 32 bytes for what A
//    sends and 32 for what B sends. Every line after that is base64(AES-256-GCM), with the line's number as nonce, so
//    a line that is changed, repeated, left out or moved ends the connection.
// 3. Not the same group, and a person has opened "Pair a phone" on both: keys from ECDH alone, "lf-f2f v2 pair". B
//    commits to a random number, A shows its own, B opens the commitment (Bluetooth's numeric comparison), and both
//    phones show the same six digits. Someone in between would have to guess them: one try in a million. After the
//    person says yes on both, one phone gives the other the group key, encrypted.
// 4. A QR code instead of the digits: one phone shows 16 random bytes Q, the other scans them. Both say "q", a proof of
//    Q like "g". Keys from ECDH + Q, "lf-f2f v2 qr", and the phones go straight to the yes: scanning was the person's yes,
//    and someone who only heard the chirp does not have Q. Then the same closing as after the digits.
// 5. Anything else is a stranger: nothing more is said.
#if SWIFT_PACKAGE || SENSORS_ENABLED
import CryptoKit
import Foundation

final class FaceLinkSecure {
    static let version = 2
    /// A message of FaceLinkMessage.maxBytes, encrypted and in base64.
    static let maxLine = 24_000
    static let keyBytes = 32

    /// What a phone tells the other once the person has said yes.
    struct Info: Equatable {
        var id: Int
        var name: String
        /// Whether this phone is in a group already, and the chirp ids in use there (its own too).
        var hasGroup: Bool
        var ids: [Int]
    }

    enum Event: Equatable {
        case send(Data)
        /// The same group: `seal` and `message` work from here.
        case group
        case stranger
        /// Not in the group, but both want to pair. The phone with the smaller sid calls `begin` on one connection.
        case canPair
        /// The six digits to compare.
        case digits(String)
        /// Both phones hold the same QR secret: call `confirm` at once, no digits to compare.
        case scanned
        /// Both said yes. `key` is the group key to keep; `gave` says whose group it is.
        case paired(key: Data, other: Info, gave: Bool)
        case message(Data)
        case failed(String)
    }

    private enum State { case opening, group, canPair, commit, reveal, compare, closing, over }

    private var state = State.opening
    private let sid: String
    private let key: Data?
    private let wantsPair: Bool
    /// The one-time secret of the QR code this phone shows or has scanned.
    private let qr: Data?
    private let me: Info
    private let priv: P256.KeyAgreement.PrivateKey
    private let nonce: Data
    private let secret: Data
    private let newKey: Data

    private(set) var otherSid = ""
    private var isA = false
    private var transcript = Data()
    private var commitment = Data()
    private var sendKey: SymmetricKey?
    private var receiveKey: SymmetricKey?
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    private var saidYes = false
    private var other: Info?

    static let qrBytes = 16

    /// `random` is for tests only: private key, nonce, secret, new group key.
    init(sid: String, key: Data?, wantsPair: Bool, me: Info, qr: Data? = nil, random: [Data]? = nil) {
        self.sid = sid
        self.key = key?.count == Self.keyBytes ? key : nil
        self.wantsPair = wantsPair
        self.qr = qr?.count == Self.qrBytes ? qr : nil
        self.me = me
        priv = random.flatMap { try? P256.KeyAgreement.PrivateKey(rawRepresentation: $0[0]) } ?? P256.KeyAgreement.PrivateKey()
        nonce = random?[1] ?? Self.randomBytes(16)
        secret = random?[2] ?? Self.randomBytes(32)
        newKey = random?[3] ?? Self.randomBytes(Self.keyBytes)
    }

    static func randomBytes(_ n: Int) -> Data { SymmetricKey(size: .init(bitCount: n * 8)).withUnsafeBytes { Data($0) } }

    private var pub: Data { priv.publicKey.x963Representation }

    /// The first line of a connection, from both phones.
    func opening() -> Data {
        var o: [String: Any] = ["v": Self.version, "sid": sid, "pub": pub.base64EncodedString(),
                                "n": nonce.base64EncodedString(), "pair": wantsPair]
        if let key { o["g"] = Self.proof(key, pub: pub, nonce: nonce).base64EncodedString() }
        if let qr { o["q"] = Self.proof(qr, pub: pub, nonce: nonce, label: "lf-f2f qr").base64EncodedString() }
        return Self.line(o)
    }

    private static func proof(_ key: Data, pub: Data, nonce: Data, label: String = "lf-f2f group") -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(label.utf8) + pub + nonce, using: SymmetricKey(data: key)))
    }

    /// What the QR code says: "lfpair1:" and the secret in base64.
    static func qrText(_ secret: Data) -> String { "lfpair1:" + secret.base64EncodedString() }
    static func qrSecret(_ text: String) -> Data? {
        guard text.hasPrefix("lfpair1:"), let d = Data(base64Encoded: String(text.dropFirst(8))), d.count == qrBytes else { return nil }
        return d
    }

    func receive(_ line: Data) -> [Event] {
        guard line.count <= Self.maxLine else { return fail("line too long") }
        switch state {
        case .opening: return opened(line)
        case .group:
            guard let m = unseal(line) else { return fail("a line did not decrypt") }
            return [.message(m)]
        case .canPair:
            // The other phone begins on this connection.
            guard Self.object(line)?["go"] as? Int == 1 else { return fail("expected go") }
            return started()
        case .commit:
            // A waits for B's commitment, then shows its number.
            guard isA, let c = Self.bytes(Self.object(line), "c", 32) else { return fail("expected a commitment") }
            commitment = c
            state = .reveal
            return [.send(Self.line(["r": secret.base64EncodedString()]))]
        case .reveal:
            guard let r = Self.bytes(Self.object(line), "r", 32) else { return fail("expected a number") }
            if isA {
                guard Self.commit(transcript, r) == commitment else { return fail("the number is not the one promised") }
                return compare(a: secret, b: r, send: [])
            }
            return compare(a: r, b: secret, send: [.send(Self.line(["r": secret.base64EncodedString()]))])
        case .compare, .closing:
            guard let m = unseal(line), let o = Self.object(m) else { return fail("a line did not decrypt") }
            return closing(o)
        case .over: return []
        }
    }

    private func opened(_ line: Data) -> [Event] {
        guard let o = Self.object(line), o["v"] as? Int == Self.version, let s = o["sid"] as? String, !s.isEmpty, s.unicodeScalars.count <= 32,
              let theirPub = Self.bytes(o, "pub", 65), let theirNonce = Self.bytes(o, "n", 16),
              theirPub != pub, let theirKey = try? P256.KeyAgreement.PublicKey(x963Representation: theirPub),
              let shared = try? priv.sharedSecretFromKeyAgreement(with: theirKey) else { return fail("not a phone of this version") }
        otherSid = s
        isA = pub.lexicographicallyPrecedes(theirPub)
        transcript = isA ? pub + nonce + theirPub + theirNonce : theirPub + theirNonce + pub + nonce
        let dh = shared.withUnsafeBytes { Data($0) }
        if let key, let g = Self.bytes(o, "g", 32),
           HMAC<SHA256>.isValidAuthenticationCode(g, authenticating: Data("lf-f2f group".utf8) + theirPub + theirNonce,
                                                  using: SymmetricKey(data: key)) {
            derive(dh + key, info: "lf-f2f v2 group")
            state = .group
            return [.group]
        }
        if let qr, let q = Self.bytes(o, "q", 32),
           HMAC<SHA256>.isValidAuthenticationCode(q, authenticating: Data("lf-f2f qr".utf8) + theirPub + theirNonce,
                                                  using: SymmetricKey(data: qr)) {
            derive(dh + qr, info: "lf-f2f v2 qr")
            state = .compare
            return [.scanned]
        }
        guard wantsPair, o["pair"] as? Bool == true else {
            state = .over
            return [.stranger]
        }
        derive(dh, info: "lf-f2f v2 pair")
        state = .canPair
        return [.canPair]
    }

    private func derive(_ ikm: Data, info: String) {
        let okm = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: Data(SHA256.hash(data: transcript)),
                                         info: Data(info.utf8), outputByteCount: 64).withUnsafeBytes { Data($0) }
        let a = SymmetricKey(data: okm.prefix(32)), b = SymmetricKey(data: okm.suffix(32))
        sendKey = isA ? a : b
        receiveKey = isA ? b : a
    }

    // MARK: Pairing

    /// The phone with the smaller sid begins, on one connection only: two phones may hold two.
    func begin() -> [Event] {
        guard state == .canPair else { return [] }
        return [.send(Self.line(["go": 1]))] + started()
    }

    private func started() -> [Event] {
        if isA { state = .commit; return [] }
        state = .reveal
        return [.send(Self.line(["c": Self.commit(transcript, secret).base64EncodedString()]))]
    }

    private static func commit(_ t: Data, _ r: Data) -> Data { Data(SHA256.hash(data: Data("lf-f2f commit".utf8) + t + r)) }

    private func compare(a: Data, b: Data, send: [Event]) -> [Event] {
        state = .compare
        let h = SHA256.hash(data: Data("lf-f2f digits".utf8) + transcript + a + b)
        let n = h.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000
        return send + [.digits(String(format: "%06llu", n))]
    }

    /// Lengths in the protocol are Unicode code points: Swift and Java count a text's characters differently.
    static let maxName = 40
    static func shortName(_ s: String) -> String { String(String.UnicodeScalarView(s.unicodeScalars.prefix(maxName))) }

    /// The person says that both phones show the same digits.
    func confirm() -> [Event] {
        guard state == .compare, !saidYes else { return [] }
        saidYes = true
        let o: [String: Any] = ["ok": 1, "id": me.id, "name": Self.shortName(me.name), "has": me.hasGroup && key != nil, "ids": me.ids]
        return [.send(seal(Self.json(o)) ?? Data())] + give()
    }

    private func closing(_ o: [String: Any]) -> [Event] {
        if state == .compare {
            guard other == nil, o["ok"] as? Int == 1, let id = o["id"] as? Int, (1...63).contains(id), let name = o["name"] as? String,
                  name.unicodeScalars.count <= Self.maxName, let has = o["has"] as? Bool, let ids = o["ids"] as? [Int], ids.count <= 63,
                  ids.allSatisfy({ (1...63).contains($0) }) else { return fail("expected a yes") }
            other = Info(id: id, name: name, hasGroup: has, ids: ids)
            return give()
        }
        guard let other else { return fail("out of order") }
        if gives {
            guard o["got"] as? Int == 1 else { return fail("expected got") }
            state = .over
            return [.paired(key: groupToGive, other: other, gave: true)]
        }
        guard let k = Self.bytes(o, "k", Self.keyBytes), let got = seal(Self.json(["got": 1])) else { return fail("expected a key") }
        state = .over
        return [.send(got), .paired(key: k, other: other, gave: false)]
    }

    /// The phone that is in a group gives its key; when both or neither are, A does.
    private var gives: Bool {
        let mine = me.hasGroup && key != nil, theirs = other?.hasGroup ?? false
        return mine == theirs ? isA : mine
    }

    private var groupToGive: Data { me.hasGroup ? key ?? newKey : newKey }

    private func give() -> [Event] {
        guard saidYes, other != nil else { return [] }
        state = .closing
        guard gives, let k = seal(Self.json(["k": groupToGive.base64EncodedString()])) else { return [] }
        return [.send(k)]
    }

    // MARK: Encryption

    private static func number(_ n: UInt64) -> AES.GCM.Nonce {
        var d = Data(count: 4)
        withUnsafeBytes(of: n.bigEndian) { d.append(contentsOf: $0) }
        return try! AES.GCM.Nonce(data: d)
    }

    /// One encrypted line; nil before the phones know each other.
    func seal(_ plain: Data) -> Data? {
        guard let sendKey, state == .group || state == .compare || state == .closing,
              let box = try? AES.GCM.seal(plain, using: sendKey, nonce: Self.number(sent)) else { return nil }
        sent += 1
        return (box.ciphertext + box.tag).base64EncodedData() + Data([0x0A])
    }

    private func unseal(_ line: Data) -> Data? {
        guard let receiveKey, let d = Data(base64Encoded: line), d.count >= 16,
              let box = try? AES.GCM.SealedBox(nonce: Self.number(received), ciphertext: d.dropLast(16), tag: d.suffix(16)),
              let plain = try? AES.GCM.open(box, using: receiveKey) else { return nil }
        received += 1
        return plain
    }

    // MARK: Lines

    private func fail(_ why: String) -> [Event] {
        state = .over
        return [.failed(why)]
    }

    private static func json(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data() }
    private static func line(_ o: [String: Any]) -> Data { json(o) + Data([0x0A]) }
    private static func object(_ d: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] }
    private static func bytes(_ o: [String: Any]?, _ k: String, _ n: Int) -> Data? {
        guard let s = o?[k] as? String, let d = Data(base64Encoded: s), d.count == n else { return nil }
        return d
    }
}
#endif
