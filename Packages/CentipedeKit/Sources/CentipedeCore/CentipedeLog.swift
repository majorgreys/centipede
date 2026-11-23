/// Unified-logging subsystem for every Centipede binary. Each entry point
/// (app, CLI, MCP) also assigns it to `RoonKitLog.subsystem` (and
/// `HQPlayerKitLog.subsystem` where linked) before anything logs, so
/// `log show --predicate 'subsystem == "io.github.majorgreys.centipede"'`
/// still shows the packages' messages.
public enum CentipedeLog {
    public static let subsystem = "io.github.majorgreys.centipede"
}
