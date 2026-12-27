/*
 * <netdb.h> for WASI: wasi-libc has none (no sockets, no name resolution).
 * busybox's libbb.h includes it unconditionally; the lookup functions are
 * provided by libocmwasi.a and always fail.
 */
#ifndef OCM_WASI_NETDB_H
#define OCM_WASI_NETDB_H

#include <stddef.h>
#include <sys/types.h>
#include <sys/socket.h>

struct hostent {
    char *h_name;
    char **h_aliases;
    int h_addrtype;
    int h_length;
    char **h_addr_list;
};

struct netent {
    char *n_name;
    char **n_aliases;
    int n_addrtype;
    uint32_t n_net;
};

struct protoent {
    char *p_name;
    char **p_aliases;
    int p_proto;
};

struct servent {
    char *s_name;
    char **s_aliases;
    int s_port;
    char *s_proto;
};

struct addrinfo {
    int ai_flags;
    int ai_family;
    int ai_socktype;
    int ai_protocol;
    socklen_t ai_addrlen;
    struct sockaddr *ai_addr;
    char *ai_canonname;
    struct addrinfo *ai_next;
};

#define AI_PASSIVE     1
#define AI_CANONNAME   2
#define AI_NUMERICHOST 4
#define AI_V4MAPPED    8
#define AI_ALL         16
#define AI_ADDRCONFIG  32
#define NI_NUMERICHOST 1
#define NI_NUMERICSERV 2
#define NI_NOFQDN      4
#define NI_NAMEREQD   8
#define NI_DGRAM      16

#define EAI_AGAIN    -1
#define EAI_BADFLAGS -2
#define EAI_FAIL     -3
#define EAI_FAMILY   -4
#define EAI_MEMORY   -5
#define EAI_NONAME   -6
#define EAI_OVERFLOW -7
#define EAI_SERVICE  -8
#define EAI_SOCKTYPE -9
#define EAI_SYSTEM   -10

extern int h_errno;
#define HOST_NOT_FOUND 1
#define TRY_AGAIN      2
#define NO_RECOVERY    3
#define NO_DATA        4
#define NO_ADDRESS     NO_DATA

struct hostent *gethostbyname(const char *name);
struct hostent *gethostbyaddr(const void *addr, socklen_t len, int type);
struct servent *getservbyname(const char *name, const char *proto);
struct protoent *getprotobyname(const char *name);
const char *hstrerror(int err);
int getaddrinfo(const char *node, const char *service, const struct addrinfo *hints, struct addrinfo **res);
void freeaddrinfo(struct addrinfo *res);
const char *gai_strerror(int errcode);
int getnameinfo(const struct sockaddr *sa, socklen_t salen, char *host, socklen_t hostlen, char *serv, socklen_t servlen, int flags);
void endhostent(void);
void endservent(void);
void endprotoent(void);

#endif /* OCM_WASI_NETDB_H */
