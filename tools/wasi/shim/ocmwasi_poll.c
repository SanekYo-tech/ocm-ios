/*
 * ocmwasi - poll_oneoff: sleeping and "polling" without a host poll.
 *
 * wasi-libc implements nanosleep(), sleep(), usleep(), poll() and select()
 * on top of the WASI call poll_oneoff. The wasm3 embedded in ios_system does
 * not link that import (its source marks it "TODO?"), so any program that
 * sleeps aborts with:
 *
 *     Error: missing imported function ('wasi_snapshot_preview1.poll_oneoff')
 *
 * env.sh links every module with
 *     -Wl,--wrap=__imported_wasi_snapshot_preview1_poll_oneoff
 * which routes the import here instead:
 *  - a subscription that is only a clock (what the sleep functions use) is
 *    honoured by waiting on clock_time_get until the deadline. This busy-waits
 *    (there is nothing to block on), so `sleep 10` costs one core for 10 s.
 *  - descriptor subscriptions are reported as ready immediately: preview 1
 *    has no way to ask the host whether a descriptor has data, and the only
 *    alternative is failing. The following read()/write() then blocks or
 *    returns as it would have without the poll, which is the right result for
 *    the way the tools use poll() (xz: stdin or the self-pipe; busybox
 *    less/vi: a key press with a timeout). A program that relies on poll()
 *    to *wait* when nothing is ready would busy-loop instead.
 * wasmtime's own poll_oneoff behaves the same for the sleep case.
 *
 * Names follow wasi-libc 34's <wasi/api.h> (witx-style types).
 */

#include <stddef.h>
#include <wasi/api.h>

/* bit 0 of subscription_clock_t::flags: timeout is absolute */
#define OCM_SUBCLOCKFLAG_ABSOLUTE 1

__wasi_errno_t __wrap___imported_wasi_snapshot_preview1_poll_oneoff(
    const __wasi_subscription_t *in,
    __wasi_event_t *out,
    __wasi_size_t nsubs,
    __wasi_size_t *nevents)
{
    __wasi_timestamp_t now = 0;
    int have_deadline = 0, have_fd = 0;
    __wasi_clockid_t clock_id = __WASI_CLOCKID_MONOTONIC;
    __wasi_timestamp_t deadline = 0;
    __wasi_size_t i;

    for (i = 0; i < nsubs; i++) {
        if (in[i].u.tag == __WASI_EVENTTYPE_CLOCK)
            continue;
        have_fd = 1;
        out[i].userdata = in[i].userdata;
        out[i].error = __WASI_ERRNO_SUCCESS;
        out[i].type = in[i].u.tag;
        out[i].fd_readwrite.nbytes = 1;
        out[i].fd_readwrite.flags = 0;
    }
    if (have_fd) {
        /* ready now: no need to wait for the clock */
        *nevents = nsubs;
        for (i = 0; i < nsubs; i++) {
            if (in[i].u.tag == __WASI_EVENTTYPE_CLOCK) {
                out[i].userdata = in[i].userdata;
                out[i].error = __WASI_ERRNO_SUCCESS;
                out[i].type = __WASI_EVENTTYPE_CLOCK;
            }
        }
        return __WASI_ERRNO_SUCCESS;
    }

    /* Earliest deadline over all clock subscriptions. */
    for (i = 0; i < nsubs; i++) {
        const __wasi_subscription_clock_t *c = &in[i].u.u.clock;
        __wasi_timestamp_t at = c->timeout;
        if (!(c->flags & OCM_SUBCLOCKFLAG_ABSOLUTE)) {
            __wasi_errno_t r = __wasi_clock_time_get(c->id, 1, &now);
            if (r != __WASI_ERRNO_SUCCESS)
                return r;
            at += now;
        }
        if (!have_deadline || at < deadline) {
            deadline = at;
            have_deadline = 1;
            clock_id = c->id;
        }
    }

    if (have_deadline) {
        for (;;) {
            __wasi_timestamp_t t;
            __wasi_errno_t r = __wasi_clock_time_get(clock_id, 1, &t);
            if (r != __WASI_ERRNO_SUCCESS)
                return r;
            if (t >= deadline)
                break;
        }
    }

    for (i = 0; i < nsubs; i++) {
        out[i].userdata = in[i].userdata;
        out[i].error = __WASI_ERRNO_SUCCESS;
        out[i].type = __WASI_EVENTTYPE_CLOCK;
    }
    *nevents = nsubs;
    return __WASI_ERRNO_SUCCESS;
}
