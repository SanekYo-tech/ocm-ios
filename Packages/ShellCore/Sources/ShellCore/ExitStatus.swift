/// Exit codes in the spirit of POSIX shells and coreutils.
///
/// ShellCore reports every outcome as an `Int32` so builtin and external
/// commands look the same to the execution plan.
public enum ExitStatus {
    /// Successful termination.
    public static let ok: Int32 = 0
    /// Generic failure, the default for most errors.
    public static let general: Int32 = 1
    /// Usage error (coreutils convention).
    public static let usage: Int32 = 2
    /// The command exceeded its deadline (GNU `timeout` convention).
    public static let timeout: Int32 = 124
    /// The command was found but could not be executed.
    public static let notExecutable: Int32 = 126
    /// The command was not found.
    public static let notFound: Int32 = 127
    /// The command was killed by SIGINT (128 + 2).
    public static let killed: Int32 = 130

    /// `true` when `status` is `ok`.
    public static func isSuccess(_ status: Int32) -> Bool {
        status == ok
    }
}
