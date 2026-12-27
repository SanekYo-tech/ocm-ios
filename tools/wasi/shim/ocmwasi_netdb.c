/*
 * ocmwasi - name resolution: WASI has no sockets and no resolver.
 * Declarations in shim/include/netdb.h; everything fails, quickly.
 */

#include <errno.h>
#include <netdb.h>

int h_errno = HOST_NOT_FOUND;

struct hostent *gethostbyname(const char *name) { (void)name; h_errno = HOST_NOT_FOUND; return NULL; }
struct hostent *gethostbyaddr(const void *addr, socklen_t len, int type) { (void)addr; (void)len; (void)type; h_errno = HOST_NOT_FOUND; return NULL; }
struct servent *getservbyname(const char *name, const char *proto) { (void)name; (void)proto; return NULL; }
struct protoent *getprotobyname(const char *name) { (void)name; return NULL; }
void endhostent(void) {}
void endservent(void) {}
void endprotoent(void) {}

int getaddrinfo(const char *node, const char *service, const struct addrinfo *hints, struct addrinfo **res)
{
    (void)node; (void)service; (void)hints;
    if (res) *res = NULL;
    return EAI_NONAME;
}

void freeaddrinfo(struct addrinfo *res) { (void)res; }

const char *gai_strerror(int errcode)
{
    (void)errcode;
    return "Name or service not known (WASI has no networking)";
}

int getnameinfo(const struct sockaddr *sa, socklen_t salen, char *host, socklen_t hostlen, char *serv, socklen_t servlen, int flags)
{
    (void)sa; (void)salen; (void)host; (void)hostlen; (void)serv; (void)servlen; (void)flags;
    return EAI_FAIL;
}
