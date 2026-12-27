/*
 * ocmwasi - termios: there is no terminal.
 *
 * Every descriptor in a wasm command is a file or a pipe created by
 * ios_system; isatty() is false for all of them. These report ENOTTY so that
 * editors, pagers and password prompts take their non-interactive path
 * instead of failing to build (wasi-libc 34 has no <termios.h> at all).
 */

#include <errno.h>
#include <termios.h>

int tcgetattr(int fd, struct termios *termios_p)
{
    (void)fd; (void)termios_p;
    errno = ENOTTY;
    return -1;
}

int tcsetattr(int fd, int optional_actions, const struct termios *termios_p)
{
    (void)fd; (void)optional_actions; (void)termios_p;
    errno = ENOTTY;
    return -1;
}

int tcsendbreak(int fd, int duration) { (void)fd; (void)duration; errno = ENOTTY; return -1; }
int tcdrain(int fd) { (void)fd; return 0; }
int tcflush(int fd, int queue_selector) { (void)fd; (void)queue_selector; errno = ENOTTY; return -1; }
int tcflow(int fd, int action) { (void)fd; (void)action; errno = ENOTTY; return -1; }

void cfmakeraw(struct termios *termios_p)
{
    (void)termios_p;
}

speed_t cfgetispeed(const struct termios *termios_p) { (void)termios_p; return B38400; }
speed_t cfgetospeed(const struct termios *termios_p) { (void)termios_p; return B38400; }
int cfsetispeed(struct termios *termios_p, speed_t speed) { (void)termios_p; (void)speed; return 0; }
int cfsetospeed(struct termios *termios_p, speed_t speed) { (void)termios_p; (void)speed; return 0; }
int cfsetspeed(struct termios *termios_p, speed_t speed) { (void)termios_p; (void)speed; return 0; }

pid_t tcgetpgrp(int fd) { (void)fd; errno = ENOTTY; return -1; }
int tcsetpgrp(int fd, pid_t pgrp) { (void)fd; (void)pgrp; errno = ENOTTY; return -1; }
