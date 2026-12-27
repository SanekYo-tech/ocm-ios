#!/usr/bin/env bash
# build-busybox.sh - BusyBox 1.38 (multi-call binary) for wasm32-wasi.
#
# BusyBox is the one tool that *can* dispatch by name: one module, hundreds
# of applets, selected through argv[0]. ios_system sets argv[0] to the module's
# file name, so a copy or symlink named `ls.wasm3` runs `ls` - after the patch
# in patches/busybox/ strips the `.wasm3` suffix from the applet name.
#
# Configuration starts from `make defconfig` (the upstream default: most
# applets, conservative features) and then switches off what cannot build or
# cannot mean anything on WASI:
#   - sockets: every networking applet (nc, wget, ping, ip, ifconfig, ...)
#   - no users, no crypt(), no tty: login/passwd/su/getty/vlock/chpasswd
#   - kernel, init, mount, module, device and filesystem tools: init, mount,
#     fdisk, mkfs, mdev, modprobe, hwclock, dmesg, eject, ...
#   - utmp/wtmp accounting, the syslog daemon and readers, shadow passwords
#     (wasi-libc has none of them; applets that *log* through syslog() keep
#     working, the calls are no-ops in the shim)
#   - terminals: stty, setserial, script, cttyhack, console tools (no tty)
#   - ash job control (needs a controlling terminal and real signals)
# Everything that is merely impossible at run time (fork/exec: `tar -z`
# helpers, `find -exec`, `xargs`, pipes in ash) is kept: it compiles against
# the shim and fails politely at run time. See the applet list in MANIFEST.md.
#
# The shells run applets in-process (FEATURE_SH_STANDALONE + NOFORK), so
# `ash -c 'ls'` works without a fork. ash needs setjmp: it builds against
# shim/include/setjmp.h (a setjmp that never jumps, see shim/ocmwasi_setjmp.c).
# The same header covers the decompressors' error recovery (gzip/bzip2
# inflate), `test` and vi.
set -euo pipefail
. "$(dirname "$0")/common.sh"

TOOL=busybox
IFS='|' read -r _ VER TB SHA U1 <<<"$(pin busybox)"
src="$(prepare_src "$TOOL" "$VER" "$TB" "$SHA" "$U1")"
ensure_compat_lib
start_timer "$TOOL"

cd "$src"
# Edit .config directly: since 1.37 busybox ships no scripts/config helper.
cfg() {
    local op="$1" s="$2"
    case "$op" in
        -e) sed -i -E "s|^# CONFIG_${s} is not set\$|CONFIG_${s}=y|" .config ;;
        -d) sed -i -E "s|^CONFIG_${s}=.*\$|# CONFIG_${s} is not set|" .config ;;
        *) die "cfg: $op" ;;
    esac
}
# off <symbol>...: disable each symbol that exists in this busybox version
off() {
    local s
    for s in "$@"; do
        grep -qE "^(# )?CONFIG_${s}(=| is not set)" .config && cfg -d "$s"
    done
    return 0
}
wasibb_config() {
    # --- build hygiene: clang warns more than gcc ---
    off WERROR
    # --- shells: run applets in-process, since nothing can be exec'ed ---
    cfg -e FEATURE_SH_STANDALONE
    cfg -e FEATURE_SH_NOFORK
    off ASH_JOB_CONTROL                     # controlling tty, tcsetpgrp, signals
    # --- no utmp/wtmp accounting, no syslog daemon, no shadow passwords ---
    off FEATURE_UTMP FEATURE_WTMP SYSLOGD KLOGD LOGREAD FEATURE_IPC_SYSLOG FEATURE_SHADOW \
        FEATURE_SHADOWPASSWDS USE_BB_SHADOW
    # --- no sockets: every networking applet and helper ---
    off NC NC_SERVER NC_EXTRA NC_110_COMPAT WGET WGET_HTPASSWD TFTP TFTPD \
        PING PING6 IFCONFIG IFUPDOWN NETSTAT NETSTAT_FEATURE ROUTE \
        TELNET TELNETD HTTPD HTTPD_CGI HTTPD_PROXY_INETD_INETD_COMPAT \
        INETD NTPD NTPD_SERVER DNSD UDHCPD UDHCPC TRACEROUTE \
        FEATURE_IPV6 FEATURE_UNIX_LOCAL FEATURE_IP_ROUTE FEATURE_IP_TUNNEL FEATURE_IP_RULE \
        FEATURE_IP_SHORT_NAMES FEATURE_IP_RARE_PROTOCOLS \
        FEATURE_IFCONFIG_BROADCAST_PLUS FEATURE_IFCONFIG_IPV6 FEATURE_IFCONFIG_HW \
        FEATURE_IFCONFIG_STATUS FEATURE_IFUPDOWN_IPV4 FEATURE_IFUPDOWN_IPV6 \
        FEATURE_WGET_STATUSBAR FEATURE_WGET_AUTHENTICATION FEATURE_WGET_LONG_OPTIONS \
        FEATURE_WGET_TIMEOUT FEATURE_WGET_HTTPS \
        ARP ARPING BRCTL DNSDOMAINNAME HOSTNAME ETHER_WAKE FTPD FTPGET FTPPUT \
        IP IPADDR IPLINK IPROUTE IPRULE IPNEIGH IPCALC IPTUNNEL NETCAT \
        FEATURE_IP_ADDRESS FEATURE_IP_LINK FEATURE_IP_NEIGH FEATURE_IP_LINK_CAN IFDOWN IFUP \
        IFENSLAVE IFPLUGD NAMEIF NBDCLIENT NSLOOKUP PSCAN SLATTACH TC TCPSVD \
        TUNCTL ZCIP DHCPRELAY FEATURE_UDHCPC_ARPING FEATURE_UDHCPC_PORT \
        FEATURE_UDHCPC_DEFAULT_SCRIPT FEATURE_UDHCPC_SANITIZEHOST
    # --- no users, no crypt(), no tty ---
    off PASSWD LOGIN GETTY SULOGIN SU VLOCK CHPASSWD CRYPTPW MKPASSWD \
        ADDUSER ADDGROUP DELUSER DELGROUP FEATURE_ADDUSER_TO_GROUP \
        USE_BB_PWD_GRP USE_BB_SHADOW \
        STTY SETSERIAL SCRIPT CTTYHACK KBD_MODE SHOWKEY CONSPY BEEP FBSPLASH SETSID \
        START_STOP_DAEMON GETFATTR SETFATTR CROND
    # --- kernel / init / module / device / filesystem applets ---
    off INIT LINUXRC HALT REBOOT POWEROFF PIVOT_ROOT SWITCH_ROOT MOUNT UMOUNT MOUNTPOINT \
        MKSWAP SWAPON SWAPOFF FDISK BLOCKDEV MKE2FS MKFS_EXT2 MKFS_MINIX MKFS_REISER MKDOSFS MKFS_VFAT \
        LOADKMAP OPENVT CLOSEVT SETCONSOLE SETLOGCONS SETFONT LOADFONT FBSET \
        VCONFIG TASKSET CHRT IONICE \
        RUNSV SV SVC SVOK RUNSVDIR SVLOGD CHPST ENVDIR ENVUIDGID SETUIDGID SOFTLIMIT RUN_INIT \
        ACPID BLKDISCARD BLKID BOOTCHARTD DMESG EJECT FATATTR FDFLUSH FDFORMAT FREERAMDISK \
        FSFREEZE FSTRIM HWCLOCK RTCWAKE I2CDETECT I2CDUMP I2CGET I2CSET I2CTRANSFERF I2CTRANSFER \
        HDPARM \
        IPCRM IPCS LINUX32 LINUX64 SETARCH MDEV \
        MODPROBE_SMALL INSMOD RMMOD LSMOD MODINFO MODPROBE DEPMOD \
        MT NANDDUMP NANDWRITE PARTPROBE FINDFS RAIDAUTORUN READAHEAD \
        NSENTER RENICE SEEDRNG SETPRIV UBIATTACH UBIDETACH UBIMKVOL UBIRMVOL UBIRSVOL \
        UBIUPDATEVOL UBIRENAME UEVENT UNSHARE VOLUMEID FEATURE_VOLUMEID \
        FEATURE_MOUNT_LOOP LOSETUP FEATURE_SETPRIV_CAPABILITIES \
        NICE MPSTAT FUSER TIME WATCHDOG MESG ADJTIMEX \
        FREE UPTIME   # read Linux's sysinfo/procfs: nothing to report here
    return 0
}

if [ ! -f .config.ocm ]; then
    log "busybox: defconfig + WASI adjustments"
    make defconfig >/dev/null
    wasibb_config
    # `yes ''` answers every newly-visible question with the default; it dies
    # from SIGPIPE at the end, which pipefail would turn into a failure.
    # Disabling a symbol can make kconfig re-ask about its dependents (and
    # pick their default), so apply the adjustments a second time afterwards.
    ( set +o pipefail; yes '' | make oldconfig >/dev/null )
    wasibb_config
    ( set +o pipefail; yes '' | make oldconfig >/dev/null )
    cp .config .config.ocm
else
    cp .config.ocm .config
fi

# Flags travel with CC: busybox's Kbuild has no CPPFLAGS hook that reaches
# every object. LDFLAGS/LDLIBS on the command line override its defaults.
# --undefined=busybox_main: busybox's main() lives in an archive (libbb/lib.a)
# and nothing references it - wasi-libc's crt1 calls __main_void, which a
# weak definition in libc.a satisfies (a plain --undefined=main does not pull
# the archive member either). Without a pulled root object, busybox's trylink
# "proves" that no library is needed and happily produces an 8 KB binary that
# contains only _start.
# Always start from a clean tree: a partial build (or a `make -k`) can leave
# empty built-in.o archives behind.
make -s clean >/dev/null 2>&1 || true
make -j"$JOBS" CC="$CC $CPPFLAGS" AR="$AR" RANLIB="$RANLIB" NM="$NM" STRIP="$STRIP" \
     LDFLAGS="$LDFLAGS -Wl,--undefined=busybox_main" LDLIBS="$LDLIBS" busybox

# sanity: the multi-call binary must at least list its applets
size=$(stat -c %s "$src/busybox")
[ "$size" -gt 100000 ] || die "busybox is only $size bytes: incomplete link"
gnu_export "$TOOL" "$src/busybox" busybox
end_timer "$TOOL"
