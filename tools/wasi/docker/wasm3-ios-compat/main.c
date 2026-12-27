/*
 * Entry point for the native build of the app's WebAssembly interpreter.
 *
 * `wasm3()` is ios_system v3.0.6's own driver (shell_cmds_ios/wasm3.c), the
 * code behind the `wasm3` command that ios_system inserts as argv[0] when it
 * finds a `<name>.wasm3` file on its PATH. Its contract is:
 *
 *     wasm3 <module-path> [args...]
 *
 * and the module sees argv[0] = basename(module-path), followed by the args.
 */
#include "ios_error.h"

int wasm3(int argc, char** argv);

int main(int argc, char** argv)
{
    thread_stdin = stdin;
    thread_stdout = stdout;
    thread_stderr = stderr;
    return wasm3(argc, argv);
}
