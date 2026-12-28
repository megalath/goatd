import Foundation

/// The one-time permission that lets Goatd stop the Mac from sleeping when the
/// charger is plugged in with the lid closed.
///
/// Only `pmset disablesleep` survives that, and it needs admin rights. This rule
/// lets one user run exactly these two commands without a password, nothing else.
public enum LidPermission {
    public static let tool = "/usr/bin/pmset"
    public static func arguments(sleepDisabled: Bool) -> [String] { ["-a", "disablesleep", sleepDisabled ? "1" : "0"] }

    public static func rule(uid: UInt32) -> String {
        let commands = [true, false].map { ([tool] + arguments(sleepDisabled: $0)).joined(separator: " ") }
        return "#\(uid) ALL=(root) NOPASSWD: \(commands.joined(separator: ", "))"
    }

    /// Runs as root, once. A broken rule can stop sudo from working, so the file
    /// is checked before it gets its name. sudo skips names with a dot in them.
    public static func installScript(uid: UInt32, directory: String = "/etc/sudoers.d") -> String {
        """
        set -e
        /bin/mkdir -p \(directory)
        file=$(/usr/bin/mktemp \(directory)/new.XXXXXX)
        trap '/bin/rm -f "$file"' EXIT
        echo '\(rule(uid: uid))' > "$file"
        /bin/chmod 0440 "$file"
        /usr/sbin/visudo -cf "$file"
        /bin/mv -f "$file" \(directory)/goatd-keep-awake
        """
    }

    /// Holding all sleep also blocks the sleep that protects the Mac, so let go
    /// when it is about to run out of power or is far too hot.
    public static func mustLetGo(batteryPercent: Int?, onBattery: Bool, thermalState: ProcessInfo.ThermalState) -> Bool {
        if thermalState == .critical { return true }
        return onBattery && (batteryPercent ?? 100) <= 5
    }
}
