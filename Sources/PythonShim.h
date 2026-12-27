#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

BOOL OCMPythonIsCommand(NSString *command);
BOOL OCMPythonAvailable(void);
NSString *OCMPythonRun(NSString *command, NSString *cwd);
// Like OCMPythonRun, with `input` as what the script reads from standard input: the text of a
// pipe into python (`cat notes.txt | python3 count.py`).
NSString *OCMPythonRunWithInput(NSString *command, NSString *cwd, NSString *input);
int OCMPythonLastExit(void);

// Interrupts the script that OCMPythonRun is currently executing: the script receives
// KeyboardInterrupt at its next bytecode boundary, OCMPythonRun returns the output captured
// so far and OCMPythonLastExit() reports 130. Thread-safe, callable from any thread while a
// run is in progress; a call made when nothing runs is a harmless no-op.
void OCMPythonCancel(void);

NS_ASSUME_NONNULL_END
