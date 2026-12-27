/*
 * Stub of the SDK's <dispatch/dispatch.h> for the Linux compile check (dev/check-objc.ps1).
 * The umbrella of Apple's libdispatch public headers; here it pulls in the sub-header stubs
 * of this directory (base, time, object, queue, block, semaphore, once).  group, source, data,
 * io and workloop are not part of the stub: code that includes only <dispatch/group.h> or
 * calls their functions fails the check on purpose -- add the SDK header's declarations
 * (verbatim, not from memory) when that happens.
 *
 * Keep the signatures identical: a wrong signature here would hide a real error in the sources.
 */
#ifndef __DISPATCH_H__
#define __DISPATCH_H__

#define __DISPATCH_INDIRECT__ 1

#include <dispatch/base.h>
#include <dispatch/time.h>
#include <dispatch/object.h>
#include <dispatch/queue.h>
#include <dispatch/block.h>
#include <dispatch/semaphore.h>
#include <dispatch/once.h>

#undef __DISPATCH_INDIRECT__

#endif /* __DISPATCH_H__ */
