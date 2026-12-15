import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: libtorrent-probe <temporary directory>\n", stderr)
    exit(2)
}
var report: UnsafeMutablePointer<CChar>?
var error: UnsafeMutablePointer<CChar>?
let result = cv_torrent_probe(CommandLine.arguments[1], { message in
    if let message { print(String(cString: message)) }
}, &report, &error)
defer {
    cv_torrent_probe_free(report)
    cv_torrent_probe_free(error)
}
if result != 0 {
    fputs("Probe failed: \(error.map { String(cString: $0) } ?? "unknown error")\n", stderr)
    exit(1)
}
guard let report,
      let data = String(cString: report).data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data),
      let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else {
    fputs("Invalid bridge result\n", stderr)
    exit(1)
}
print(String(decoding: pretty, as: UTF8.self))
