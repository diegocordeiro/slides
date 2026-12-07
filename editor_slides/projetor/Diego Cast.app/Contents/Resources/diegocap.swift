// diegocap – captura a tela do Mac (ScreenCaptureKit), codifica em H.264 por hardware
// (VideoToolbox) e envia ao Diego Cast no Fire TV. Compilado automaticamente pelo projetar.sh.
//
// Uso: diegocap --host IP [--port 7000] [--display 1] [--width 1920] [--height 1080]
//               [--fps 30] [--bitrate 6000000] [--out arquivo.h264 --seconds 4] [--list]
// Códigos de saída: 2 = conexão perdida, 3 = sem permissão de Gravação de Tela, 4 = tela inválida

import Foundation
import CoreMedia
import CoreVideo
import CoreGraphics
import VideoToolbox
import ScreenCaptureKit
import AppKit
import CryptoKit
import ApplicationServices

func arg(_ name: String, _ def: String) -> String {
    let a = CommandLine.arguments
    if let i = a.firstIndex(of: name), i + 1 < a.count { return a[i + 1] }
    return def
}

func say(_ s: String) {
    FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
}

func fail(_ msg: String, _ code: Int32) -> Never {
    say(msg)
    exit(code)
}

let host = arg("--host", "")
let port = UInt16(arg("--port", "7000")) ?? 7000
let displayN = Int(arg("--display", "1")) ?? 1
var W = Int(arg("--width", "1920")) ?? 1920
var H = Int(arg("--height", "1080")) ?? 1080
/// Celular/tablet: tela virtual "Retina" (texto nítido, metade do tamanho em pontos)
let hiDPI = CommandLine.arguments.contains("--hidpi")
/// Espelhar num aparelho que não é 16:9: envia na proporção da tela do Mac (sem faixas extras)
let fitAspect = CommandLine.arguments.contains("--fit-aspect")
/// Tamanho da tela do aparelho quando a projeção começou ("2184x1968"); se mudar (Fold aberto/fechado), sai com código 9
let deviceSize = arg("--device-size", "")
let screenName = arg("--screen-name", "Diego Cast (TV)")
var followDeviceSize = false

// MARK: - Monitor Retina no celular/tablet
//
// "--panel 2184x1968@368": a tela do aparelho (pixels e pixels por polegada). "--texto mac|maior|espaco|nativo":
// quantos pontos por polegada (130 = como o Mac e o iPad no Sidecar). A área de trabalho é escolhida em PONTOS
// pelo tamanho físico da tela e desenhada com 2 pixels por ponto (Retina), como o Sidecar faz.
struct Panel {
    let nativeW: Int, nativeH: Int, dpi: Double
    let ptsW: Int, ptsH: Int            // área de trabalho escolhida (pontos)
    var pixW: Int { ptsW * 2 }
    var pixH: Int { ptsH * 2 }
    /// Todas as opções de tamanho, em pixels (Retina = metade em pontos), da maior área para a menor
    let options: [(w: Int, h: Int)]
    var mm: CGSize { CGSize(width: Double(nativeW) / dpi * 25.4, height: Double(nativeH) / dpi * 25.4) }
}

let textoArg = arg("--texto", "mac").lowercased()
let panel: Panel? = {
    let spec = arg("--panel", "")
    let parts = spec.split(separator: "@")
    guard parts.count == 2, let dpi = Double(parts[1]), dpi > 50 else { return nil }
    let wh = parts[0].split(separator: "x")
    guard wh.count == 2, let nw = Int(wh[0]), let nh = Int(wh[1]), nw > 0, nh > 0 else { return nil }
    // Pontos para uma densidade (pontos por polegada), sem passar da tela nativa em 2×
    func pts(_ d: Double) -> (Int, Int) {
        let w = min(nw / 2, Int((Double(nw) / dpi * d).rounded()))
        let h = min(nh / 2, Int((Double(nh) / dpi * d).rounded()))
        return (max(320, w), max(240, h))
    }
    let densities: [String: Double] = ["maior": 120, "mac": 130, "espaco": 150]
    var opts: [(w: Int, h: Int)] = [(nw / 2 * 2, nh / 2 * 2)]                       // nativo (pixel a pixel)
    for d in [150.0, 130.0, 120.0] { let p = pts(d); opts.append((p.0 * 2, p.1 * 2)) }
    var seen = Set<String>()
    opts = opts.filter { seen.insert("\($0.w)x\($0.h)").inserted }
    let chosen = textoArg == "nativo" ? (nw / 2, nh / 2) : pts(densities[textoArg] ?? 130)
    return Panel(nativeW: nw, nativeH: nh, dpi: dpi, ptsW: chosen.0, ptsH: chosen.1, options: opts)
}()
/// Mandado ao aparelho no canal de controle: o tamanho de tela para o qual o monitor foi montado
var extAnnounce = ""

// Toque no celular → mouse do Mac: área da tela capturada (pontos globais) e onde ela fica dentro da imagem (0–1)
var ptrBounds = CGRect.zero
var ptrContent = CGRect(x: 0, y: 0, width: 1, height: 1)
var ptrDown = false
var lastClickAt = 0.0
var lastClickPt = CGPoint.zero
var clickCount: Int64 = 1

func handleSize(_ cmd: String) {
    let p = cmd.split(separator: " ")
    guard p.count == 3, let w = Int(p[1]), let h = Int(p[2]), w > 0, h > 0 else { return }
    let now = "\(w)x\(h)"
    // Monitor estendido fica no tamanho da tela interna; com o Fold fechado o aparelho pede para abrir.
    step("tela do aparelho agora: \(now)")
}

func pointer(_ cmd: String) {
    let p = cmd.split(separator: " ")
    guard p.count == 4, ptrBounds.width > 0 else { return }
    let kind = String(p[1])
    let src = CGEventSource(stateID: .hidSystemState)
    if kind == "S" {
        guard let dx = Int32(p[2]), let dy = Int32(p[3]) else { return }
        CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)?
            .post(tap: .cghidEventTap)
        return
    }
    guard let fx = Double(p[2]), let fy = Double(p[3]) else { return }
    let nx = CGFloat(min(1.0, max(0.0, (fx - Double(ptrContent.minX)) / Double(ptrContent.width))))
    let ny = CGFloat(min(1.0, max(0.0, (fy - Double(ptrContent.minY)) / Double(ptrContent.height))))
    let pt = CGPoint(x: ptrBounds.minX + nx * (ptrBounds.width - 1), y: ptrBounds.minY + ny * (ptrBounds.height - 1))
    func post(_ t: CGEventType, _ b: CGMouseButton = .left, clicks: Int64 = 1) {
        guard let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: pt, mouseButton: b) else { return }
        if t != .mouseMoved { e.setIntegerValueField(.mouseEventClickState, value: clicks) }
        e.post(tap: .cghidEventTap)
    }
    switch kind {
    case "C":
        let now = CFAbsoluteTimeGetCurrent()
        clickCount = (now - lastClickAt < 0.4 && hypot(pt.x - lastClickPt.x, pt.y - lastClickPt.y) < 24) ? clickCount + 1 : 1
        lastClickAt = now; lastClickPt = pt
        post(.mouseMoved); post(.leftMouseDown, clicks: clickCount); post(.leftMouseUp, clicks: clickCount)
    case "D": post(.mouseMoved); post(.leftMouseDown); ptrDown = true
    case "M": post(ptrDown ? .leftMouseDragged : .mouseMoved)
    case "U": post(ptrDown ? .leftMouseUp : .mouseMoved); ptrDown = false
    case "R": post(.mouseMoved); post(.rightMouseDown, .right); post(.rightMouseUp, .right)
    default: break
    }
}
let FPS = Int(arg("--fps", "30")) ?? 30
var BR = Int(arg("--bitrate", "6000000")) ?? 6_000_000
let outFile = arg("--out", "")
let seconds = Double(arg("--seconds", "0")) ?? 0
let listOnly = CommandLine.arguments.contains("--list")
let verbose = CommandLine.arguments.contains("--verbose")
func step(_ s: String) { if verbose { say("· " + s) } }
let controlPort = UInt16(arg("--control-port", "0")) ?? 0
let checkOnly = CommandLine.arguments.contains("--check")
/// "--open URL --title T": pede para a TV abrir uma aula do site de slides e sai (sem projetar).
let openURL: String? = { let v = arg("--open", ""); return v.isEmpty ? nil : v }()
let ignoreSlideKeys = CommandLine.arguments.contains("--no-keys")
/// HEVC (H.265): ~30–40% menos dados que H.264 na mesma qualidade (texto mais nítido). "--codec h264" volta ao anterior.
let useHEVC = arg("--codec", "hevc").lowercased() != "h264"

// MARK: - Segurança (mesmo protocolo do app da TV: SecureChannel.java)
//
// Pareamento: código de 20 caracteres mostrado na TV → master = HKDF-SHA256(código, "DiegoCast-v1", "master").
// Por conexão: "DCS1" | propósito | nonceMac(16) → nonceTV(16) | HMAC(master,"srv"…) → HMAC(master,"cli"…).
// Registros: tamanho(4) | AES-256-GCM(nonce = 0000|contador de 8 bytes, aad = tamanho).

enum Sec {
    static func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

    static func hkdf(_ ikm: [UInt8], salt: [UInt8], info: [UInt8]) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt, info: info, outputByteCount: 32)
    }

    static func raw(_ k: SymmetricKey) -> [UInt8] { k.withUnsafeBytes { Array($0) } }

    static func hmac(_ key: SymmetricKey, _ data: [UInt8]) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: data, using: key))
    }

    static func equal(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var d: UInt8 = 0
        for i in 0..<a.count { d |= a[i] ^ b[i] }
        return d == 0
    }

    static func master(fromCode code: String) -> SymmetricKey {
        let norm = code.uppercased().filter { ($0 >= "A" && $0 <= "Z") || ($0 >= "0" && $0 <= "9") }
        return hkdf(bytes(norm), salt: bytes("DiegoCast-v1"), info: bytes("master"))
    }

    static func random(_ n: Int) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        return b
    }
}

/** Lê o código de pareamento da entrada padrão (nunca da linha de comando, onde ficaria visível). */
let pairingCode: String = {
    guard CommandLine.arguments.contains("--key-stdin") else { return "" }
    return readLine(strippingNewline: true) ?? ""
}()

func tcpConnect(_ host: String, _ port: UInt16, timeout: Int = 5) -> Int32? {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    if fd < 0 { return nil }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    if inet_pton(AF_INET, host, &addr.sin_addr) != 1 { close(fd); return nil }
    let r = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    if r != 0 { close(fd); return nil }
    var tv = timeval(tv_sec: timeout, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    var one: Int32 = 1
    setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    return fd
}

func writeAll(_ fd: Int32, _ d: [UInt8]) -> Bool {
    var off = 0
    while off < d.count {
        let n = d.withUnsafeBufferPointer { p in Darwin.write(fd, p.baseAddress! + off, d.count - off) }
        if n <= 0 { return false }
        off += n
    }
    return true
}

func readExact(_ fd: Int32, _ count: Int) -> [UInt8]? {
    var buf = [UInt8](repeating: 0, count: count)
    var off = 0
    while off < count {
        let n = buf.withUnsafeMutableBufferPointer { p in Darwin.read(fd, p.baseAddress! + off, count - off) }
        if n <= 0 { return nil }
        off += n
    }
    return buf
}

enum LinkError: Error { case network, notPaired }

/** Canal autenticado e cifrado com a TV. */
final class SecureLink: @unchecked Sendable {
    let fd: Int32
    private let sendKey: SymmetricKey, recvKey: SymmetricKey
    private var sendCtr: UInt64 = 0, recvCtr: UInt64 = 0

    /// Protocolo v2 ("DCS2"): além do código de pareamento, cada conexão faz uma troca de chaves
    /// ECDH P-256 temporária. As chaves temporárias somem no fim: quem gravar o tráfego não consegue
    /// decifrá-lo depois, mesmo que um dia descubra o código (sigilo futuro).
    init(fd: Int32, purpose: UInt8) throws {
        self.fd = fd
        let master = Sec.master(fromCode: pairingCode)
        let cn = Sec.random(16)
        let eph = P256.KeyAgreement.PrivateKey()
        let macPub = Array(eph.publicKey.x963Representation)          // 65 bytes: 04 | X | Y
        var hello: [UInt8] = Sec.bytes("DCS2")
        hello.append(purpose); hello += cn; hello += macPub
        guard writeAll(fd, hello),
              let resp = readExact(fd, 16 + 65 + 32) else { throw LinkError.network }
        let sn = Array(resp[0..<16]), tvPub = Array(resp[16..<81]), tagS = Array(resp[81..<113])
        var transcript: [UInt8] = [purpose]
        transcript += cn; transcript += sn; transcript += macPub; transcript += tvPub
        // A TV prova que conhece o código ANTES de o Mac mandar qualquer coisa: barra TVs falsas e
        // impede que alguém no meio troque as chaves temporárias.
        guard Sec.equal(tagS, Sec.hmac(master, Sec.bytes("srv2") + transcript)) else { throw LinkError.notPaired }
        guard let peer = try? P256.KeyAgreement.PublicKey(x963Representation: tvPub),
              let secret = try? eph.sharedSecretFromKeyAgreement(with: peer) else { throw LinkError.notPaired }
        guard writeAll(fd, Sec.hmac(master, Sec.bytes("cli2") + transcript)) else { throw LinkError.network }
        let shared: [UInt8] = secret.withUnsafeBytes { Array($0) }
        let ikm = shared + Sec.raw(master)
        sendKey = Sec.hkdf(ikm, salt: cn + sn, info: Sec.bytes("c2s") + [purpose])
        recvKey = Sec.hkdf(ikm, salt: cn + sn, info: Sec.bytes("s2c") + [purpose])
    }

    private static func be32(_ v: Int) -> [UInt8] { [UInt8((v >> 24) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)] }

    private static func nonce(_ c: UInt64) -> [UInt8] {
        var n = [UInt8](repeating: 0, count: 12)
        for k in 0..<8 { n[11 - k] = UInt8((c >> (8 * UInt64(k))) & 0xff) }
        return n
    }

    func seal(_ pt: [UInt8]) -> [UInt8]? {
        let hdr = SecureLink.be32(pt.count + 16)
        guard let nonce = try? AES.GCM.Nonce(data: SecureLink.nonce(sendCtr)),
              let box = try? AES.GCM.seal(pt, using: sendKey, nonce: nonce, authenticating: hdr) else { return nil }
        sendCtr += 1
        return hdr + Array(box.ciphertext) + Array(box.tag)
    }

    /** Próximo registro decifrado; nil se a conexão caiu ou o registro foi alterado/reenviado. */
    func readRecord() -> [UInt8]? {
        guard let hdr = readExact(fd, 4) else { return nil }
        let n = Int(hdr[0]) << 24 | Int(hdr[1]) << 16 | Int(hdr[2]) << 8 | Int(hdr[3])
        guard n >= 16, n <= 1 << 20, let ct = readExact(fd, n),
              let nonce = try? AES.GCM.Nonce(data: SecureLink.nonce(recvCtr)),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ct[0..<(n - 16)], tag: ct[(n - 16)..<n]),
              let pt = try? AES.GCM.open(box, using: recvKey, authenticating: hdr) else { return nil }
        recvCtr += 1
        return Array(pt)
    }
}

/// Escrita no canal de controle a partir de duas linhas de execução (comandos e sinal de vida).
final class ControlWriter: @unchecked Sendable {
    private let fd: Int32
    private let link: SecureLink
    private let lock = NSLock()
    private var alive = true
    init(fd: Int32, link: SecureLink) { self.fd = fd; self.link = link }
    func send(_ m: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard alive, let r = link.seal(Array(m.utf8)) else { return false }
        return writeAll(fd, r)
    }
    func stop() { lock.lock(); alive = false; lock.unlock() }
}

// MARK: - Controle remoto da TV → teclas no Mac

/** Recebe (cifrado) os botões do controle do Fire TV e aperta as teclas correspondentes no Mac. */
func startControl(host: String, port: UInt16, onKeyFrameRequest: @escaping @Sendable () -> Void) {
    let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary   // = kAXTrustedCheckOptionPrompt
    if !ignoreSlideKeys && !AXIsProcessTrustedWithOptions(opts) {
        say("AVISO_ACESSIBILIDADE: libere o Diego Cast/Terminal em Ajustes → Privacidade e Segurança → Acessibilidade para passar slides pelo controle")
    }
    let keys: [String: CGKeyCode] = ["R": 124, "L": 123, "U": 126, "D": 125, "PLAY": 49]   // só estas teclas
    let t = Thread {
        while true {
            if let fd = tcpConnect(host, port) {
                if let link = try? SecureLink(fd: fd, purpose: UInt8(ascii: "C")) {
                    // A TV manda sinal de vida a cada 5 s; 15 s sem nada = TV parou de responder
                    var tv = timeval(tv_sec: 15, tv_usec: 0)
                    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                    step("controle autenticado")
                    let writer = ControlWriter(fd: fd, link: link)
                    if !extAnnounce.isEmpty { _ = writer.send("EXT \(extAnnounce)") }
                    let pinger = Thread {
                        while true {
                            Thread.sleep(forTimeInterval: 5)
                            if !writer.send("PING") { return }
                        }
                    }
                    pinger.start()
                    var lastRx = Date()
                    while let rec = link.readRecord() {
                        lastRx = Date()
                        guard let cmd = String(bytes: rec, encoding: .ascii) else { continue }
                        if cmd == "PING" { continue }
                        if cmd.hasPrefix("BYE ") {
                            let why = String(cmd.dropFirst(4))
                            say("MOTIVO: " + (why == "app" ? "o app Diego Cast foi fechado na TV"
                                : why == "tela" ? "a imagem foi coberta na TV (proteção de tela, outro app ou TV desligada)"
                                : why == "codigo" ? "o código de pareamento foi trocado na TV" : why))
                            continue
                        }
                        if cmd == "KEY" { onKeyFrameRequest(); continue }    // a TV precisa de um quadro-chave
                        if cmd.hasPrefix("SIZE ") { handleSize(cmd); continue }   // tamanho da tela do aparelho
                        if cmd.hasPrefix("P ") { if !ignoreSlideKeys { pointer(cmd) }; continue }   // toque → mouse
                        if cmd == "NOHEVC" { fail("SEM_HEVC: a TV não decodifica HEVC; voltando para H.264", 7) }
                        guard !ignoreSlideKeys, let code = keys[cmd] else { continue }
                        let src = CGEventSource(stateID: .hidSystemState)
                        CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)?.post(tap: .cghidEventTap)
                        CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)?.post(tap: .cghidEventTap)
                    }
                    if Date().timeIntervalSince(lastRx) >= 14 { say("MOTIVO: a TV parou de responder (sem sinal de vida por 15 s)") }
                    writer.stop()
                }
                close(fd)
            }
            Thread.sleep(forTimeInterval: 1.5)
        }
    }
    t.start()
}

func firstAttachment(_ sb: CMSampleBuffer) -> NSDictionary? {
    guard let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false),
          CFArrayGetCount(arr) > 0, let v = CFArrayGetValueAtIndex(arr, 0) else { return nil }
    return unsafeBitCast(v, to: CFDictionary.self) as NSDictionary
}

// MARK: - Saída (TCP para a TV, ou arquivo no modo de teste)

final class Sink: @unchecked Sendable {
    private var fd: Int32 = -1
    private let lock = NSLock()
    private var link: SecureLink?
    private var connected = false
    private var reconnecting = false
    var bytes = 0
    /// Chamado ao reconectar: a TV precisa de um quadro-chave para voltar a mostrar a imagem
    var onReconnected: (@Sendable () -> Void)?

    init() {
        if !outFile.isEmpty {
            fd = open(outFile, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
            if fd < 0 { fail("Não consegui criar \(outFile)", 1) }
            connected = true
            return
        }
        if pairingCode.isEmpty { fail("NAO_PAREADO: este Mac ainda não foi pareado com a TV", 5) }
        // Primeira conexão: a TV tem de responder ANTES de qualquer tela virtual ser criada
        if !connectOnce(fatal: true) { fail("Não conectou em \(host):\(port) (o Diego Cast está aberto na TV?)", 2) }
    }

    /// Conecta e faz o aperto de mão. Falta de pareamento é sempre fatal; rede fora só é fatal na primeira vez.
    private func connectOnce(fatal: Bool) -> Bool {
        guard let f = tcpConnect(host, port) else { return false }
        let l: SecureLink
        do {
            l = try SecureLink(fd: f, purpose: UInt8(ascii: useHEVC ? "h" : "v"))
        } catch LinkError.notPaired {
            close(f)
            fail("NAO_PAREADO: a TV em \(host) não reconheceu o código (pareie de novo, ou não é a sua TV)", 5)
        } catch {
            close(f)
            if fatal { fail("A TV não completou o aperto de mão seguro (app da TV desatualizado?)", 6) }
            return false
        }
        var noTimeout = timeval(tv_sec: 0, tv_usec: 0)
        setsockopt(f, SOL_SOCKET, SO_RCVTIMEO, &noTimeout, socklen_t(MemoryLayout<timeval>.size))
        // Envio travado por mais de 4 s = TV fora do ar (desligada, sem Wi‑Fi): não deixa o codificador preso
        var sendTimeout = timeval(tv_sec: 4, tv_usec: 0)
        setsockopt(f, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, socklen_t(MemoryLayout<timeval>.size))
        var lowat: Int32 = 64 * 1024   // TCP_NOTSENT_LOWAT (0x201): limita o que fica na fila de envio
        setsockopt(f, Int32(IPPROTO_TCP), 0x201, &lowat, socklen_t(MemoryLayout<Int32>.size))
        var sndbuf: Int32 = 512 * 1024
        setsockopt(f, SOL_SOCKET, SO_SNDBUF, &sndbuf, socklen_t(MemoryLayout<Int32>.size))
        lock.lock()
        fd = f; link = l; connected = true
        lock.unlock()
        return true
    }

    func send(_ d: [UInt8], ptsUs: UInt64 = 0) {
        lock.lock()
        guard connected else { lock.unlock(); return }          // reconectando: descarta o quadro
        var out = d
        if let l = link {                        // em rede: sempre cifrado, com o horário de captura na frente
            var ts = [UInt8](repeating: 0, count: 8)
            for k in 0..<8 { ts[7 - k] = UInt8((ptsUs >> (8 * UInt64(k))) & 0xff) }
            guard let sealed = l.seal(ts + d) else { lock.unlock(); fail("Falha ao cifrar o vídeo", 1) }
            out = sealed
        }
        if !writeAll(fd, out) {
            if !outFile.isEmpty { lock.unlock(); fail("Falha ao gravar \(outFile)", 1) }
            close(fd); fd = -1; link = nil; connected = false
            let start = !reconnecting
            reconnecting = true
            lock.unlock()
            if start { startReconnect() }
            return
        }
        bytes += d.count
        lock.unlock()
    }

    /// A tela virtual e a captura continuam; só a conexão com a TV é refeita (as janelas não mudam de lugar).
    private func startReconnect() {
        say("RECONECTANDO: a TV parou de receber a imagem; tentando de novo por até 2 minutos")
        let t = Thread { [self] in
            let began = Date()
            var waits: [Double] = [2, 5, 10]
            var attempt = 0
            while Date().timeIntervalSince(began) < 120 {
                let w = waits.isEmpty ? 15 : waits.removeFirst()
                Thread.sleep(forTimeInterval: w)
                attempt += 1
                if connectOnce(fatal: false) {
                    lock.lock(); reconnecting = false; lock.unlock()
                    say("RECONECTADO: a TV voltou (tentativa \(attempt))")
                    onReconnected?()
                    return
                }
                say("RECONECTANDO: tentativa \(attempt) sem resposta da TV")
            }
            fail("TV_FORA: a TV não voltou em 2 minutos; projeção encerrada", 10)
        }
        t.start()
    }
}

// MARK: - Codificador H.264 (hardware)

final class Encoder: @unchecked Sendable {
    private var session: VTCompressionSession?
    private let sink: Sink
    var encoded = 0
    private static let startCode: [UInt8] = [0, 0, 0, 1]
    // Access Unit Delimiter: avisa a TV que o quadro terminou, para exibir sem esperar o próximo
    private static let audAVC: [UInt8] = [0, 0, 0, 1, 0x09, 0xF0]
    private static let audHEVC: [UInt8] = [0, 0, 0, 1, 0x46, 0x01, 0x50]   // NAL tipo 35, pic_type 2
    private var nalLengthSize = 4

    init(sink: Sink) {
        self.sink = sink
        var s: VTCompressionSession?
        let lowLatency = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl as String: true] as CFDictionary
        var st = VTCompressionSessionCreate(allocator: nil, width: Int32(W), height: Int32(H),
                                            codecType: useHEVC ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
                                            encoderSpecification: lowLatency, imageBufferAttributes: nil,
                                            compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
                                            compressionSessionOut: &s)
        if st != noErr || s == nil {
            st = VTCompressionSessionCreate(allocator: nil, width: Int32(W), height: Int32(H),
                                            codecType: useHEVC ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
                                            encoderSpecification: nil, imageBufferAttributes: nil,
                                            compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
                                            compressionSessionOut: &s)
        }
        guard st == noErr, let sess = s else { fail("Não consegui iniciar o codificador \(useHEVC ? "HEVC" : "H.264") (\(st))", 1) }
        VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_ProfileLevel,
                             value: useHEVC ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel)
        VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_AverageBitRate, value: BR as CFNumber)
        VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: FPS as CFNumber)
        // Quadro-chave a cada 5 s só por segurança: a TV pede um na hora quando precisa (menos picos = sem travadas)
        VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: (FPS * 5) as CFNumber)
        VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 5 as CFNumber)
        // Não segura quadros dentro do codificador (cada quadro sai assim que é codificado)
        VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: 0 as CFNumber)
        if #available(macOS 13.0, *) {
            VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue)
        }
        // Evita picos de dados (que travam o Wi‑Fi e a TV): no máximo 1,5x a taxa média em qualquer segundo
        let limits = [NSNumber(value: Double(BR) / 8.0 * 1.5), NSNumber(value: 1.0)] as CFArray
        VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_DataRateLimits, value: limits)
        VTCompressionSessionPrepareToEncodeFrames(sess)
        session = sess
    }

    private let keyLock = NSLock()
    private var wantKey = false
    private var lastForced = 0.0

    /** Chamado quando a TV pede um quadro-chave (no máx. ~3 por segundo). */
    func requestKeyFrame() {
        keyLock.lock(); defer { keyLock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastForced < 0.3 { return }
        lastForced = now
        wantKey = true
    }

    func encode(_ pb: CVPixelBuffer, pts: CMTime) {
        guard let sess = session else { return }
        keyLock.lock()
        let force = wantKey
        wantKey = false
        keyLock.unlock()
        let props: CFDictionary? = force
            ? ([kVTEncodeFrameOptionKey_ForceKeyFrame as String: true] as CFDictionary) : nil
        VTCompressionSessionEncodeFrame(sess, imageBuffer: pb, presentationTimeStamp: pts,
                                        duration: .invalid, frameProperties: props,
                                        infoFlagsOut: nil) { [weak self] status, _, sb in
            guard status == noErr, let sb = sb, let self = self else { return }
            self.emit(sb)
        }
    }

    func finish() {
        if let s = session { VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid) }
    }

    private func emit(_ sb: CMSampleBuffer) {
        var out: [UInt8] = []
        var key = true
        if let a = firstAttachment(sb), let notSync = a[kCMSampleAttachmentKey_NotSync as String] as? Bool, notSync {
            key = false
        }
        // Quadro-chave: manda SPS/PPS antes (a TV precisa deles para começar a decodificar)
        if key, let fmt = CMSampleBufferGetFormatDescription(sb) {
            var count = 0
            var hdrLen: Int32 = 4
            if useHEVC {
                CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, parameterSetIndex: 0,
                    parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                    parameterSetCountOut: &count, nalUnitHeaderLengthOut: &hdrLen)
            } else {
                CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: 0,
                    parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                    parameterSetCountOut: &count, nalUnitHeaderLengthOut: &hdrLen)
            }
            if hdrLen >= 1 && hdrLen <= 4 { nalLengthSize = Int(hdrLen) }
            for i in 0..<count {
                var p: UnsafePointer<UInt8>?
                var size = 0
                let st = useHEVC
                    ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, parameterSetIndex: i,
                        parameterSetPointerOut: &p, parameterSetSizeOut: &size,
                        parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                    : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: i,
                        parameterSetPointerOut: &p, parameterSetSizeOut: &size,
                        parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                if st == noErr, let p = p {
                    out += Encoder.startCode
                    out += Array(UnsafeBufferPointer(start: p, count: size))
                }
            }
        }
        // Converte AVCC (tamanho de 4 bytes) para Annex B (start codes)
        guard let bb = CMSampleBufferGetDataBuffer(sb) else { return }
        let total = CMBlockBufferGetDataLength(bb)
        var buf = [UInt8](repeating: 0, count: total)
        guard CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: total, destination: &buf) == kCMBlockBufferNoErr else { return }
        var i = 0
        let L = nalLengthSize
        while i + L <= total {
            var len = 0
            for k in 0..<L { len = (len << 8) | Int(buf[i + k]) }
            i += L
            if len <= 0 || i + len > total { break }
            out += Encoder.startCode
            out += buf[i..<(i + len)]
            i += len
        }
        out += useHEVC ? Encoder.audHEVC : Encoder.audAVC
        let t = CMSampleBufferGetPresentationTimeStamp(sb)
        let us = t.isValid ? UInt64(max(0, t.seconds) * 1_000_000) : 0
        sink.send(out, ptsUs: us)
        encoded += 1
    }
}

// MARK: - Captura (ScreenCaptureKit)

final class Capture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "diegocap.capture")
    private let encoder: Encoder
    private var last: CVPixelBuffer?
    private var lastAt: TimeInterval = 0
    private let t0 = ProcessInfo.processInfo.systemUptime
    private var timer: DispatchSourceTimer?
    var captured = 0

    init(encoder: Encoder) { self.encoder = encoder }

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
    private func pts() -> CMTime { CMTime(seconds: now() - t0, preferredTimescale: 1_000_000) }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferIsValid(sb) else { return }
        // Só quadros completos (o ScreenCaptureKit também manda avisos de "tela parada")
        if let a = firstAttachment(sb), let raw = a[SCStreamFrameInfo.status.rawValue] as? Int,
           let status = SCFrameStatus(rawValue: raw), status != .complete {
            return
        }
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        last = pb
        lastAt = now()
        captured += 1
        encoder.encode(pb, pts: pts())
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        fail("Captura interrompida pelo macOS: \(error.localizedDescription)", 3)
    }

    /** Com a tela parada (slide estático) o macOS não manda quadros: reenviamos o último 2x por segundo. */
    func startRepeater() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.5, repeating: 0.5)
        t.setEventHandler { [weak self] in
            guard let self = self, let pb = self.last else { return }
            if self.now() - self.lastAt > 0.45 { self.encoder.encode(pb, pts: self.pts()) }
        }
        t.resume()
        timer = t
    }
}

// MARK: - Principal

/// Põe a tela virtual no modo "Retina" (cada ponto = 2×2 pixels): no celular o texto fica nítido e legível.
@discardableResult
func useRetinaMode(_ id: CGDirectDisplayID, pixelsWide: Int, pixelsHigh: Int) -> Bool {
    var listed = ""
    for _ in 0..<20 {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(id, opts) as? [CGDisplayMode]) ?? []
        listed = modes.map { "\($0.width)x\($0.height)" + ($0.pixelWidth > $0.width ? "@2x" : "") }.joined(separator: " ")
        if let m = modes.first(where: { $0.pixelWidth == pixelsWide && $0.pixelHeight == pixelsHigh && $0.width * 2 == $0.pixelWidth }) {
            var cfg: CGDisplayConfigRef?
            if CGBeginDisplayConfiguration(&cfg) == .success {
                CGConfigureDisplayWithDisplayMode(cfg, id, m, nil)
                if CGCompleteDisplayConfiguration(cfg, .forSession) == .success {
                    say("Retina: \(m.width)x\(m.height) pontos desenhados em \(m.pixelWidth)x\(m.pixelHeight) pixels")
                    return true
                } else { CGCancelDisplayConfiguration(cfg) }
            }
            break
        }
        Thread.sleep(forTimeInterval: 0.15)
    }
    say("AVISO_RETINA: o macOS não ativou o modo Retina (modos oferecidos: \(listed.isEmpty ? "nenhum" : listed))")
    return false
}

@main
struct DiegoCap {
    static func main() async {
        signal(SIGPIPE, SIG_IGN)
        // Inicializa a conexão com o servidor de janelas (necessário para o ScreenCaptureKit numa ferramenta de terminal)
        _ = NSApplication.shared
        _ = CGMainDisplayID()
        if checkOnly {
            // Só testa o pareamento (usado pelo --parear): aperto de mão no canal de controle
            guard let fd = tcpConnect(host, controlPort == 0 ? 7002 : controlPort) else { fail("Não conectou na TV em \(host)", 2) }
            if pairingCode.count < 20 { close(fd); fail("Código vazio ou incompleto (\(pairingCode.count) caracteres recebidos)", 5) }
            do { _ = try SecureLink(fd: fd, purpose: UInt8(ascii: "C")); close(fd); say("PAREAMENTO_OK"); exit(0) }
            catch LinkError.notPaired { close(fd); fail("NAO_PAREADO: a TV respondeu, mas o código não confere", 5) }
            catch { close(fd); fail("A TV não respondeu ao aperto de mão seguro (app da TV antigo?)", 6) }
        }
        if let url = openURL {
            // Pede para a TV abrir uma aula do site de slides (pelo canal de controle cifrado) e sai.
            if pairingCode.count < 20 { fail("NAO_PAREADO: este Mac ainda não foi pareado com a TV", 5) }
            guard let fd = tcpConnect(host, controlPort == 0 ? 7002 : controlPort) else { fail("Não conectou na TV em \(host) (o Diego Cast está aberto nela?)", 2) }
            let link: SecureLink
            do { link = try SecureLink(fd: fd, purpose: UInt8(ascii: "C")) }
            catch LinkError.notPaired { close(fd); fail("NAO_PAREADO: a TV não reconheceu o código (pareie de novo)", 5) }
            catch { close(fd); fail("A TV não respondeu ao aperto de mão seguro (app da TV antigo?)", 6) }
            let title = arg("--title", "Aula").replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
            guard let rec = link.seal(Array("OPEN \(url)\t\(title)".utf8)), writeAll(fd, rec) else { close(fd); fail("A conexão com a TV caiu", 2) }
            var tv = timeval(tv_sec: 4, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            // A TV responde KEY/teclas também neste canal; procura a confirmação.
            while let r = link.readRecord(), let msg = String(bytes: r, encoding: .utf8) {
                if msg == "OPEN_OK" { close(fd); say("✔ Abrindo \"\(title)\" na TV"); exit(0) }
                if msg == "OPEN_NO" { close(fd); fail("A TV recusou o endereço (só aceita aulas de diegocordeiro.github.io/slides)", 8) }
            }
            close(fd)
            fail("A TV não confirmou: atualize o app da TV para a versão 2.4 ou mais nova", 6)
        }
        step("pedindo a lista de telas ao macOS")

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            fail("SEM_PERMISSAO: o macOS não liberou a Gravação de Tela (\(error.localizedDescription))", 3)
        }

        if listOnly {
            for (i, d) in content.displays.enumerated() { print("\(i + 1): \(d.width)x\(d.height)") }
            exit(0)
        }
        guard displayN >= 1 else { fail("Número de tela inválido", 4) }
        step("conectando na TV antes de preparar a tela")
        let sink = Sink()
        let display: SCDisplay
        var virtualDisplay: CGVirtualDisplay? = nil
        if displayN <= content.displays.count {
            display = content.displays[displayN - 1]
        } else {
            // Não existe essa tela: cria um monitor virtual para a TV (tela estendida)
            if let p = panel, hiDPI {
                // Captura e envio na resolução Retina da opção escolhida; taxa de bits acompanha a área
                let area = Double(p.pixW * p.pixH) / Double(1920 * 1080)
                BR = min(25_000_000, Int(Double(BR) * max(1, area)))
                W = p.pixW; H = p.pixH
                extAnnounce = "\(p.nativeW)x\(p.nativeH)"
            }
            say("Criando a tela virtual \"\(screenName)\" (\(W)x\(H)) para usar o aparelho como monitor estendido…")
            let desc = CGVirtualDisplayDescriptor()
            desc.queue = DispatchQueue(label: "diegocap.vdisplay")
            desc.name = screenName
            desc.maxPixelsWide = UInt32(panel.map { $0.options.map { $0.w }.max() ?? W } ?? W)
            desc.maxPixelsHigh = UInt32(panel.map { $0.options.map { $0.h }.max() ?? H } ?? H)
            desc.sizeInMillimeters = panel?.mm ?? CGSize(width: 1210, height: 680)
            desc.productID = 0x4C43
            desc.vendorID = 0x1E6D
            desc.serialNum = 1
            desc.terminationHandler = { _, _ in }
            guard let vd = CGVirtualDisplay(descriptor: desc) else { fail("O macOS recusou criar a tela virtual", 4) }
            let settings = CGVirtualDisplaySettings()
            settings.hiDPI = hiDPI ? 1 : 0
            if let p = panel, hiDPI {
                // Todas as opções aparecem em Ajustes → Telas; a escolhida vem primeiro
                var list = [(w: p.pixW, h: p.pixH)]
                for o in p.options where !(o.w == p.pixW && o.h == p.pixH) { list.append(o) }
                settings.modes = list.map { CGVirtualDisplayMode(width: UInt32($0.w), height: UInt32($0.h), refreshRate: 60) }
            } else {
                settings.modes = [CGVirtualDisplayMode(width: UInt32(W), height: UInt32(H), refreshRate: 60)]
            }
            var applied = vd.applySettings(settings)
            for _ in 0..<5 where !applied {          // a tela anterior pode ainda estar saindo: espera e tenta de novo
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                applied = vd.applySettings(settings)
            }
            if !applied { fail("O macOS recusou criar a tela virtual", 4) }
            virtualDisplay = vd
            followDeviceSize = true
            if hiDPI { useRetinaMode(vd.displayID, pixelsWide: W, pixelsHigh: H) }
            let wantedID = vd.displayID
            step("tela virtual criada (id \(wantedID)), aguardando o macOS reconhecê-la")
            var found: SCDisplay? = nil
            for _ in 0..<40 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if let c = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                   let d = c.displays.first(where: { $0.displayID == wantedID }) { found = d; break }
            }
            guard let f = found else { fail("A tela virtual não apareceu para captura", 4) }
            display = f
            say("Tela estendida pronta: arraste janelas para a direita, ou no Keynote/PowerPoint escolha apresentar nela.")
        }
        step("tela \(displayN): \(display.width)x\(display.height)")

        if fitAspect && virtualDisplay == nil && display.height > 0 {
            // Espelhando num celular: imagem na proporção do Mac (o aparelho põe as faixas, se precisar)
            let a = Double(display.width) / Double(display.height)
            H = max(2, Int((Double(W) / a).rounded()) & ~1)
        }
        ptrBounds = CGDisplayBounds(display.displayID)
        do {
            let a = Double(ptrBounds.width) / Double(max(1, ptrBounds.height)), b = Double(W) / Double(H)
            ptrContent = a > b ? CGRect(x: 0, y: (1 - b / a) / 2, width: 1, height: b / a)
                               : CGRect(x: (1 - a / b) / 2, y: 0, width: a / b, height: 1)
        }
        let cfg = SCStreamConfiguration()
        cfg.width = W
        cfg.height = H
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(FPS))
        cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        cfg.showsCursor = true
        cfg.queueDepth = 8
        cfg.backgroundColor = CGColor.black
        if #available(macOS 14.0, *) {
            cfg.preservesAspectRatio = true
            cfg.scalesToFit = true
        }

        step("criando codificador")
        let encoder = Encoder(sink: sink)
        sink.onReconnected = { encoder.requestKeyFrame() }
        step("iniciando captura")
        let capture = Capture(encoder: encoder)
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let stream = SCStream(filter: filter, configuration: cfg, delegate: capture)
        do {
            try stream.addStreamOutput(capture, type: .screen, sampleHandlerQueue: capture.queue)
            try await stream.startCapture()
        } catch {
            fail("SEM_PERMISSAO: não consegui iniciar a captura (\(error.localizedDescription))", 3)
        }
        capture.startRepeater()
        if controlPort != 0 && outFile.isEmpty {
            startControl(host: host, port: controlPort) { encoder.requestKeyFrame() }
        }
        say("CODEC \(useHEVC ? "HEVC" : "H.264")")
        say("CAPTURANDO tela \(displayN) (\(display.width)x\(display.height)) → \(W)x\(H) @ \(FPS)fps")

        let stats = DispatchSource.makeTimerSource(queue: .global())
        stats.schedule(deadline: .now() + 1, repeating: 1)
        var lastEncoded = 0
        var lastBytes = 0
        stats.setEventHandler {
            let e = encoder.encoded, b = sink.bytes
            let fps = e - lastEncoded
            let mbps = Double(b - lastBytes) * 8 / 1_000_000
            lastEncoded = e; lastBytes = b
            FileHandle.standardError.write(String(format: "\r   %2d fps · %4.1f Mbit/s · quadros enviados: %d · %.1f MB   ",
                fps, mbps, e, Double(b) / 1_048_576).data(using: .utf8)!)
        }
        stats.resume()

        if seconds > 0 {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            try? await stream.stopCapture()
            encoder.finish()
            _ = virtualDisplay
            say("\nOK")
            exit(0)
        }
        while true {
            try? await Task.sleep(nanoseconds: 3_600_000_000_000)
            _ = virtualDisplay
        }

    }
}
