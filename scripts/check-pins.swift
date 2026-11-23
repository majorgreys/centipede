#!/usr/bin/env swift
// Fails if any package pinned in both Package.resolved files has a different
// version or revision. Run by `make gen`: the root Package.resolved (app
// project pins, seeded into the generated Xcode workspace) must agree with
// a local package's Package.resolved (Packages/*/Package.resolved) on shared deps.
// Usage: swift scripts/check-pins.swift <a/Package.resolved> <b/Package.resolved>

import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("check-pins: \(message)\n".utf8))
    exit(1)
}

struct Pin: Equatable { let version: String?; let revision: String? }

func pins(_ path: String) -> [String: Pin] {
    guard let data = FileManager.default.contents(atPath: path),
          let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let list = obj["pins"] as? [[String: Any]] else {
        fail("cannot read pins from \(path)")
    }
    var result: [String: Pin] = [:]
    for p in list {
        guard let id = p["identity"] as? String else { continue }
        let state = p["state"] as? [String: Any] ?? [:]
        result[id] = Pin(version: state["version"] as? String, revision: state["revision"] as? String)
    }
    return result
}

let args = CommandLine.arguments
guard args.count == 3 else { fail("usage: check-pins.swift <a/Package.resolved> <b/Package.resolved>") }
let a = pins(args[1]), b = pins(args[2])
let mismatches = Set(a.keys).intersection(b.keys).sorted().filter { a[$0] != b[$0] }
guard mismatches.isEmpty else {
    for id in mismatches {
        let x = a[id]!, y = b[id]!
        FileHandle.standardError.write(Data(
            "check-pins: \(id): \(args[1]) has \(x.version ?? "-") @ \(x.revision ?? "-"), \(args[2]) has \(y.version ?? "-") @ \(y.revision ?? "-")\n".utf8))
    }
    fail("\(mismatches.count) shared pin(s) differ. Re-resolve and copy the workspace Package.resolved back to ./Package.resolved (see Makefile `gen`).")
}
