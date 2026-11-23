#!/usr/bin/env swift
// Post-processes `xcrun xcresulttool export attachments` output for
// `make ui-shots`:
//   - renames each "<shot>" PNG attachment to <out>/<shot>.png
//   - merges every "metrics-<shot>" JSON attachment into <out>/metrics.json
//     as {"<shot>": {"width": .., "height": ..}, ...} (points)
// Only PNGs with a matching metrics entry count as shots; XCTest's own
// failure snapshots / recordings are ignored.
// Usage: swift scripts/export-ui-shots.swift <raw-export-dir> <out-dir> [--expect N]
// Exits non-zero if the manifest is missing, no shots were exported, fewer
// than N shots were exported, or a shot lacks its PNG.
// The naming contract lives in CentipedeUITests/PopoverScreenshotTests.swift.

import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("export-ui-shots: \(message)\n".utf8))
    exit(1)
}

var args = Array(CommandLine.arguments.dropFirst())
var expected = 0
if let i = args.firstIndex(of: "--expect") {
    guard i + 1 < args.count, let n = Int(args[i + 1]) else { fail("--expect needs an integer") }
    expected = n
    args.removeSubrange(i...(i + 1))
}
guard args.count == 2 else {
    fail("usage: export-ui-shots.swift <raw-export-dir> <out-dir> [--expect N]")
}
let raw = URL(fileURLWithPath: args[0], isDirectory: true)
let out = URL(fileURLWithPath: args[1], isDirectory: true)
let fm = FileManager.default

// manifest.json: [{ "testIdentifier": ..., "attachments": [{ "exportedFileName", "suggestedHumanReadableName", ... }] }]
guard let manifestData = try? Data(contentsOf: raw.appendingPathComponent("manifest.json")) else {
    fail("no manifest.json in \(raw.path) (did xcresulttool export run?)")
}
guard let manifest = (try? JSONSerialization.jsonObject(with: manifestData)) as? [[String: Any]] else {
    fail("manifest.json: unexpected shape")
}

/// XCTest decorates suggested names (e.g. "nowPlaying-light_0_<UUID>.png").
/// Recover the attachment name the test set by stripping that decoration.
func attachmentName(_ suggested: String) -> String {
    var stem = (suggested as NSString).deletingPathExtension
    if let r = stem.range(of: #"_\d+_[0-9A-Fa-f-]{36}$"#, options: .regularExpression) {
        stem.removeSubrange(r)
    }
    return stem
}

var metrics: [String: [String: Double]] = [:]
var pngFiles: [String: URL] = [:]
for test in manifest {
    for att in (test["attachments"] as? [[String: Any]]) ?? [] {
        guard let file = att["exportedFileName"] as? String,
              let suggested = att["suggestedHumanReadableName"] as? String else { continue }
        let src = raw.appendingPathComponent(file)
        let name = attachmentName(suggested)
        let ext = (file as NSString).pathExtension.lowercased()
        if name.hasPrefix("metrics-"), ext == "json" {
            guard let data = try? Data(contentsOf: src),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let shot = obj["name"] as? String,
                  let w = obj["width"] as? Double, let h = obj["height"] as? Double else {
                fail("unreadable metrics attachment \(file)")
            }
            metrics[shot] = ["width": w, "height": h]
        } else if ext == "png" {
            pngFiles[name] = src
        }
    }
}

try fm.createDirectory(at: out, withIntermediateDirectories: true)
var exported = 0
for shot in metrics.keys.sorted() {
    guard let src = pngFiles[shot] else { fail("shot \(shot) has metrics but no PNG") }
    let dst = out.appendingPathComponent("\(shot).png")
    try? fm.removeItem(at: dst)
    try fm.copyItem(at: src, to: dst)
    exported += 1
}

let encoded = try JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys])
try encoded.write(to: out.appendingPathComponent("metrics.json"))
print("ui-shots: \(exported) shot(s) -> \(out.path)")

if exported == 0 { fail("no shots exported") }
if exported < expected { fail("expected \(expected) shots, got \(exported)") }
