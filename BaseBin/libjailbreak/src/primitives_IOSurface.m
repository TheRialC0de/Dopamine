#import "info.h"
#import "primitives.h"
#import "translation.h"
#import "kernel.h"
#import "util.h"
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurfaceRef.h>
#import <CoreGraphics/CoreGraphics.h>
#import <mach-o/dyld.h>
#include <stdio.h>
#include <unistd.h>

uint64_t IOSurfaceRootUserClient_get_surfaceClientById(uint64_t rootUserClient, uint32_t surfaceId)
{
	uint64_t surfaceClientsArray = kread_ptr(rootUserClient + 0x118);
	return kread_ptr(surfaceClientsArray + (sizeof(uint64_t)*surfaceId));
}

uint64_t IOSurfaceClient_get_surface(uint64_t surfaceClient)
{
	return kread_ptr(surfaceClient + 0x40);
}

uint64_t IOSurfaceSendRight_get_surface(uint64_t surfaceSendRight)
{
	if (gPrimitives.krwMinSafeReadSize > 0x8) {
		uint32_t zoneSize = 0x30;
		uint64_t readOffset = zoneSize - gPrimitives.krwMinSafeReadSize;

		uint8_t buf[gPrimitives.krwMinSafeReadSize];
		kreadbuf(surfaceSendRight + readOffset, &buf[0], gPrimitives.krwMinSafeReadSize);
		return UNSIGN_PTR(*(uint64_t *)(&buf[0x18 - readOffset]));
	} else {
		return kread_ptr(surfaceSendRight + 0x18);
	}
}

uint64_t IOSurface_get_ranges(uint64_t surface)
{
	return kread_ptr(surface + koffsetof(IOSurface, ranges));
}

void IOSurface_set_ranges(uint64_t surface, uint64_t ranges)
{
	kwrite64(surface + koffsetof(IOSurface, ranges), ranges);
}

uint64_t IOSurface_get_memoryDescriptor(uint64_t surface)
{
	return kread_ptr(surface + koffsetof(IOSurface, memoryDescriptor));
}

uint64_t IOMemoryDescriptor_get_ranges(uint64_t memoryDescriptor)
{
	return kread_ptr(memoryDescriptor + 0x60);
}

uint64_t IOMemoryDescriptor_set_ranges(uint64_t memoryDescriptor, uint64_t ranges)
{
	return kwrite64(memoryDescriptor + 0x60, ranges);
}

uint64_t IOMemorydescriptor_get_size(uint64_t memoryDescriptor)
{
	return kread64(memoryDescriptor + 0x50);
}

void IOMemoryDescriptor_set_size(uint64_t memoryDescriptor, uint64_t size)
{
	kwrite64(memoryDescriptor + 0x50, size);
}

void IOMemoryDescriptor_set_wired(uint64_t memoryDescriptor, bool wired)
{
	kwrite8(memoryDescriptor + 0x88, wired);
}

uint32_t IOMemoryDescriptor_get_flags(uint64_t memoryDescriptor)
{
	return kread32(memoryDescriptor + 0x20);
}

void IOMemoryDescriptor_set_flags(uint64_t memoryDescriptor, uint32_t flags)
{
	kwrite8(memoryDescriptor + 0x20, flags);
}

void IOMemoryDescriptor_set_memRef(uint64_t memoryDescriptor, uint64_t memRef)
{
	kwrite64(memoryDescriptor + 0x28, memRef);
}

uint64_t IOSurface_get_rangeCount(uint64_t surface)
{
	return kread_ptr(surface + koffsetof(IOSurface, rangeCount));
}

void IOSurface_set_rangeCount(uint64_t surface, uint32_t rangeCount)
{
	kwrite32(surface + koffsetof(IOSurface, rangeCount), rangeCount);
}

uint64_t IOSurface_port_getSendRight(mach_port_t surfaceMachPort)
{
	uint64_t surfaceSendRight = task_get_ipc_port_kobject(task_self(), surfaceMachPort);
	if (koffsetof(IOMachPort, object)) {
		if (gPrimitives.krwMinSafeReadSize > 0x8) {
			uint32_t zoneSize = koffsetof(IOMachPort, object) + 0x8; // object is the last field in IOMachPort
			uint64_t readOffset = zoneSize - gPrimitives.krwMinSafeReadSize;

			uint8_t buf[gPrimitives.krwMinSafeReadSize];
			kreadbuf(surfaceSendRight + readOffset, &buf[0], gPrimitives.krwMinSafeReadSize);
			surfaceSendRight = UNSIGN_PTR(*(uint64_t *)(&buf[gPrimitives.krwMinSafeReadSize - 0x8]));
		} else {
			surfaceSendRight = kread_ptr(surfaceSendRight + koffsetof(IOMachPort, object));
		}
	}
	return surfaceSendRight;
}

static mach_port_t IOSurface_map_getSurfacePort(uint64_t magic, uint32_t cacheMode)
{
	IOSurfaceRef surfaceRef = NULL;
	if (cacheMode != 0) {
		surfaceRef = IOSurfaceCreate((__bridge CFDictionaryRef)@{
			(__bridge NSString *)kIOSurfaceWidth : @120,
			(__bridge NSString *)kIOSurfaceHeight : @120,
			(__bridge NSString *)kIOSurfaceBytesPerElement : @4,
			(__bridge NSString *)kIOSurfaceCacheMode : @(cacheMode),
		});
	} else {
		surfaceRef = IOSurfaceCreate((__bridge CFDictionaryRef)@{
			(__bridge NSString *)kIOSurfaceWidth : @120,
			(__bridge NSString *)kIOSurfaceHeight : @120,
			(__bridge NSString *)kIOSurfaceBytesPerElement : @4,
		});
	}

	mach_port_t port = IOSurfaceCreateMachPort(surfaceRef);
	*((uint64_t *)IOSurfaceGetBaseAddress(surfaceRef)) = magic;
	IOSurfaceDecrementUseCount(surfaceRef);
	CFRelease(surfaceRef);
	return port;
}

struct IOSurface_toCleanup {
	uint64_t descriptor;
	uint64_t origRanges;       // raw qword at descriptor+0x60 before mapping
	uint64_t rangesPtr;        // canonical pointer used for the original range list
	uint64_t origRangesEntry0;
	uint64_t origRangesEntry1;
	uint64_t orig0x18;
	uint64_t orig0x28;
	uint64_t origLength0x50;
	uint64_t orig0x70;
	uint64_t orig0x90;
	uint64_t fakeRangesKva;
	uint64_t mappedPA;
	uint64_t mappedSize;
	uint64_t *fakeRangesUA;
	uint8_t origFlags0x20;
	uint8_t origWired0x88;
	uint8_t usesFakeRanges;
};

struct IOSurface_toCleanup *cleanups = NULL;
unsigned cleanupsCount = 0;

static bool IOSurface_read_exact(uint64_t addr, void *data, size_t size)
{
	for (int attempt = 0; attempt < 3; attempt++) {
		if (kreadbuf(addr, data, size) == 0) return true;
		usleep(1000);
	}
	return false;
}

static bool IOSurface_restore_qword(uint64_t addr, uint64_t expected, const char *field, uint64_t owner)
{
	int wr = -1;
	int rd = -1;
	uint64_t observed = 0;
	for (int attempt = 0; attempt < 4; attempt++) {
		wr = kwrite64(addr, expected);
		observed = 0;
		rd = kreadbuf(addr, &observed, sizeof(observed));
		if (wr == 0 && rd == 0 && observed == expected) {
			return true;
		}
		usleep(1000);
	}
	NSLog(@"[IOSurfaceCleanup] FAIL owner=%#llx field=%s addr=%#llx want=%#llx got=%#llx wr=%d rd=%d",
	      (unsigned long long)owner, field, (unsigned long long)addr,
	      (unsigned long long)expected, (unsigned long long)observed, wr, rd);
	fprintf(stderr, "[IOSurfaceCleanup] FAIL owner=%#llx field=%s addr=%#llx want=%#llx got=%#llx wr=%d rd=%d\n",
	        (unsigned long long)owner, field, (unsigned long long)addr,
	        (unsigned long long)expected, (unsigned long long)observed, wr, rd);
	fflush(stderr);
	return false;
}

static bool IOSurface_restore_byte(uint64_t addr, uint8_t expected, const char *field, uint64_t owner)
{
	int wr = -1;
	int rd = -1;
	uint8_t observed = 0;
	for (int attempt = 0; attempt < 4; attempt++) {
		wr = kwrite8(addr, expected);
		observed = 0;
		rd = kreadbuf(addr, &observed, sizeof(observed));
		if (wr == 0 && rd == 0 && observed == expected) {
			return true;
		}
		usleep(1000);
	}
	NSLog(@"[IOSurfaceCleanup] FAIL owner=%#llx field=%s addr=%#llx want=%#x got=%#x wr=%d rd=%d",
	      (unsigned long long)owner, field, (unsigned long long)addr,
	      expected, observed, wr, rd);
	fprintf(stderr, "[IOSurfaceCleanup] FAIL owner=%#llx field=%s addr=%#llx want=%#x got=%#x wr=%d rd=%d\n",
	        (unsigned long long)owner, field, (unsigned long long)addr,
	        expected, observed, wr, rd);
	fflush(stderr);
	return false;
}

static bool IOSurface_restore_entry(struct IOSurface_toCleanup *entry)
{
	uint64_t desc = entry->descriptor;
	bool ok = true;

	// Put the range pointer back first: leaving it pointing at a PAPT alias of
	// our malloc buffer makes the kernel free that buffer as an IOAddressRange
	// kalloc element when the IOSurface is destroyed.
	ok &= IOSurface_restore_qword(desc + 0x60, entry->origRanges, "ranges", desc);
	ok &= IOSurface_restore_qword(desc + 0x50, entry->origLength0x50, "length", desc);
	ok &= IOSurface_restore_qword(desc + 0x18, entry->orig0x18, "field_0x18", desc);
	ok &= IOSurface_restore_qword(desc + 0x28, entry->orig0x28, "memRef", desc);
	ok &= IOSurface_restore_qword(desc + 0x70, entry->orig0x70, "field_0x70", desc);
	ok &= IOSurface_restore_qword(desc + 0x90, entry->orig0x90, "field_0x90", desc);
	ok &= IOSurface_restore_byte(desc + 0x88, entry->origWired0x88, "wired", desc);
	ok &= IOSurface_restore_byte(desc + 0x20, entry->origFlags0x20, "flags", desc);

	if (!entry->usesFakeRanges && entry->rangesPtr != 0) {
		ok &= IOSurface_restore_qword(entry->rangesPtr, entry->origRangesEntry0, "range0", entry->rangesPtr);
		ok &= IOSurface_restore_qword(entry->rangesPtr + 8, entry->origRangesEntry1, "range1", entry->rangesPtr);
	}
	return ok;
}

int IOSurface_map_withCacheMode(uint64_t pa, uint64_t size, void **uaddr, uint32_t cacheMode)
{
	mach_port_t surfaceMachPort = IOSurface_map_getSurfacePort(1337, cacheMode);

	uint64_t surfaceSendRight = IOSurface_port_getSendRight(surfaceMachPort);
	uint64_t surface = IOSurfaceSendRight_get_surface(surfaceSendRight);
	uint64_t desc = IOSurface_get_memoryDescriptor(surface);
	uint64_t ranges = IOMemoryDescriptor_get_ranges(desc);

	struct IOSurface_toCleanup entry = { 0 };
	entry.descriptor = desc;
	entry.rangesPtr = ranges;
	entry.mappedPA = pa;
	entry.mappedSize = size;

	bool saved = true;
	saved &= IOSurface_read_exact(desc + 0x18, &entry.orig0x18, sizeof(entry.orig0x18));
	saved &= IOSurface_read_exact(desc + 0x20, &entry.origFlags0x20, sizeof(entry.origFlags0x20));
	saved &= IOSurface_read_exact(desc + 0x28, &entry.orig0x28, sizeof(entry.orig0x28));
	saved &= IOSurface_read_exact(desc + 0x50, &entry.origLength0x50, sizeof(entry.origLength0x50));
	saved &= IOSurface_read_exact(desc + 0x60, &entry.origRanges, sizeof(entry.origRanges));
	saved &= IOSurface_read_exact(desc + 0x70, &entry.orig0x70, sizeof(entry.orig0x70));
	saved &= IOSurface_read_exact(desc + 0x88, &entry.origWired0x88, sizeof(entry.origWired0x88));
	saved &= IOSurface_read_exact(desc + 0x90, &entry.orig0x90, sizeof(entry.orig0x90));
	if (!saved) {
		NSLog(@"[IOSurfaceMap] abort: failed to snapshot descriptor=%#llx pa=%#llx size=%#llx",
		      (unsigned long long)desc, (unsigned long long)pa, (unsigned long long)size);
		fprintf(stderr, "[IOSurfaceMap] abort: failed to snapshot descriptor=%#llx pa=%#llx size=%#llx\n",
		        (unsigned long long)desc, (unsigned long long)pa, (unsigned long long)size);
		fflush(stderr);
		return -1;
	}

	if (gPrimitives.krwMinSafeReadSize > 0x10) {
		// If the primitive we have cannot read <=0x10 bytes at a time, we need to create our own struct
		// And later clean it up when we have a better primitive in IOSurface_map_cleanup
		uint64_t *fakeRanges = malloc(2 * sizeof(uint64_t));
		if (!fakeRanges) return -1;
		fakeRanges[0] = pa;
		fakeRanges[1] = size;

		entry.fakeRangesUA = fakeRanges;
		entry.fakeRangesKva = phystokv(vtophys(ttep_self(), (uint64_t)fakeRanges));
		entry.usesFakeRanges = 1;
	}
	else {
		if (ranges != 0) {
			bool rangesSaved = true;
			rangesSaved &= IOSurface_read_exact(ranges, &entry.origRangesEntry0, sizeof(entry.origRangesEntry0));
			rangesSaved &= IOSurface_read_exact(ranges + 8, &entry.origRangesEntry1, sizeof(entry.origRangesEntry1));
			if (!rangesSaved) {
				NSLog(@"[IOSurfaceMap] abort: failed to snapshot range list=%#llx", (unsigned long long)ranges);
				fprintf(stderr, "[IOSurfaceMap] abort: failed to snapshot range list=%#llx\n", (unsigned long long)ranges);
				fflush(stderr);
				return -1;
			}
		}
	}

	struct IOSurface_toCleanup *grown = realloc(cleanups, (cleanupsCount + 1) * sizeof(struct IOSurface_toCleanup));
	if (!grown) {
		if (entry.fakeRangesUA) free(entry.fakeRangesUA);
		return -1;
	}
	cleanups = grown;
	cleanups[cleanupsCount++] = entry;

	if (entry.usesFakeRanges) {
		IOMemoryDescriptor_set_ranges(desc, entry.fakeRangesKva);
	}
	else if (ranges != 0) {
		kwrite64(ranges, pa);
		kwrite64(ranges+8, size);
	}

	IOMemoryDescriptor_set_size(desc, size);

	kwrite64(desc + 0x70, 0);
	kwrite64(desc + 0x18, 0);
	kwrite64(desc + 0x90, 0);

	IOMemoryDescriptor_set_wired(desc, true);

	uint32_t flags = IOMemoryDescriptor_get_flags(desc);
	IOMemoryDescriptor_set_flags(desc, (flags & ~0x410) | 0x20);

	IOMemoryDescriptor_set_memRef(desc, 0);

	IOSurfaceRef mappedSurfaceRef = IOSurfaceLookupFromMachPort(surfaceMachPort);
	*uaddr = IOSurfaceGetBaseAddress(mappedSurfaceRef);
	return 0;
}

int IOSurface_map(uint64_t pa, uint64_t size, void **uaddr) {
	return IOSurface_map_withCacheMode(pa, size, uaddr, 0);
}

int IOSurface_map_cleanup(void)
{
	if (cleanupsCount == 0) return 0;

	unsigned total = cleanupsCount;
	unsigned restored = 0;
	unsigned failed = 0;
	unsigned kept = 0;

	for (unsigned i = 0; i < total; i++) {
		struct IOSurface_toCleanup entry = cleanups[i];
		if (IOSurface_restore_entry(&entry)) {
			if (entry.fakeRangesUA) {
				free(entry.fakeRangesUA);
			}
			restored++;
		}
		else {
			cleanups[kept++] = entry;
			failed++;
			NSLog(@"[IOSurfaceCleanup] keep idx=%u desc=%#llx origRanges=%#llx fake=%#llx pa=%#llx size=%#llx",
			      i, (unsigned long long)entry.descriptor,
			      (unsigned long long)entry.origRanges,
			      (unsigned long long)entry.fakeRangesKva,
			      (unsigned long long)entry.mappedPA,
			      (unsigned long long)entry.mappedSize);
			fprintf(stderr, "[IOSurfaceCleanup] keep idx=%u desc=%#llx origRanges=%#llx fake=%#llx pa=%#llx size=%#llx\n",
			        i, (unsigned long long)entry.descriptor,
			        (unsigned long long)entry.origRanges,
			        (unsigned long long)entry.fakeRangesKva,
			        (unsigned long long)entry.mappedPA,
			        (unsigned long long)entry.mappedSize);
			fflush(stderr);
		}
	}

	cleanupsCount = kept;
	if (cleanupsCount == 0) {
		free(cleanups);
		cleanups = NULL;
	}

	NSLog(@"[IOSurfaceCleanup] done total=%u restored=%u failed=%u remaining=%u",
	      total, restored, failed, cleanupsCount);
	fprintf(stderr, "[IOSurfaceCleanup] done total=%u restored=%u failed=%u remaining=%u\n",
	        total, restored, failed, cleanupsCount);
	fflush(stderr);
	return (int)cleanupsCount;
}

static CFNumberRef CFNUM64(uint64_t value) {
    return CFNumberCreate(NULL, kCFNumberSInt64Type, (void *)&value);
}

static mach_port_t IOSurface_kalloc_getSurfacePort_16up(uint64_t size) {
	uint64_t rangesAlignedSize = ((size + 0xf) & ~0xf);

	static vm_size_t dummyPageSize = 0x4000;
	static vm_address_t dummyPage = 0;
	if (dummyPage == 0) {
		vm_allocate(mach_task_self(), &dummyPage, dummyPageSize, VM_FLAGS_ANYWHERE);
	}

	uint64_t *userspaceRanges = malloc(rangesAlignedSize);
	for (int i = 0; i < (rangesAlignedSize / sizeof(uint64_t)); i += 2) {
		userspaceRanges[i] = dummyPage;
		userspaceRanges[i+1] = dummyPageSize;
	}

    CFDataRef userspaceRangesData = CFDataCreate(kCFAllocatorDefault, (const UInt8 *)userspaceRanges, rangesAlignedSize);
    free(userspaceRanges);

    CFMutableDictionaryRef dict = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
	CFNumberRef dummyPageSizeNum = CFNUM64(dummyPageSize);
    CFDictionarySetValue(dict, CFSTR("IOSurfaceAllocSize"),     (const void *)dummyPageSizeNum);
    CFDictionarySetValue(dict, CFSTR("IOSurfaceAddressRanges"), (const void *)userspaceRangesData);

    IOSurfaceRef surfaceRef = IOSurfaceCreate(dict);
    mach_port_t port = IOSurfaceCreateMachPort(surfaceRef);
    IOSurfaceDecrementUseCount(surfaceRef);

	CFRelease(userspaceRangesData);
	CFRelease(dummyPageSizeNum);
	CFRelease(dict);

    return port;
}

uint64_t IOSurface_kalloc_16up(uint64_t size, bool leak)
{
	if (size > 0x10000) return -1; // 0x10000 is max

	while (true) {
		mach_port_t surfaceMachPort = IOSurface_kalloc_getSurfacePort_16up(size);

		uint64_t surfaceSendRight = IOSurface_port_getSendRight(surfaceMachPort);
		uint64_t surface = IOSurfaceSendRight_get_surface(surfaceSendRight);
		uint64_t va = IOSurface_get_ranges(surface);
		uint64_t vaSize = IOSurface_get_rangeCount(surface) * 0x10;

		if (vaSize < size) {
			mach_port_deallocate(mach_task_self(), surfaceMachPort);
			continue;
		}

		if (leak) {
			IOSurface_set_ranges(surface, 0);
			IOSurface_set_rangeCount(surface, 0);
		}

		return va;
	}

	return 0;
}

static mach_port_t IOSurface_kalloc_getSurfacePort_15(uint64_t size)
{
	uint64_t allocSize = 0x10;
	uint64_t *addressRangesBuf = (uint64_t *)malloc(size);
	memset(addressRangesBuf, 0, size);
	addressRangesBuf[0] = (uint64_t)malloc(allocSize);
	addressRangesBuf[1] = allocSize;
	NSData *addressRanges = [NSData dataWithBytes:addressRangesBuf length:size];
	free(addressRangesBuf);

	IOSurfaceRef surfaceRef = IOSurfaceCreate((__bridge CFDictionaryRef)@{
		@"IOSurfaceAllocSize" : @(allocSize),
		@"IOSurfaceAddressRanges" : addressRanges,
	});
	mach_port_t port = IOSurfaceCreateMachPort(surfaceRef);
	IOSurfaceDecrementUseCount(surfaceRef);
	return port;
}

uint64_t IOSurface_kalloc_15(uint64_t size, bool leak)
{
	while (true) {
		uint64_t allocSize = max(size, 0x10000);
		mach_port_t surfaceMachPort = IOSurface_kalloc_getSurfacePort_15(allocSize);

		uint64_t surfaceSendRight = task_get_ipc_port_kobject(task_self(), surfaceMachPort);
		uint64_t surface = IOSurfaceSendRight_get_surface(surfaceSendRight);
		uint64_t va = IOSurface_get_ranges(surface);

		if (kvtophys(va + allocSize) != 0) {
			mach_port_deallocate(mach_task_self(), surfaceMachPort);
			continue;
		}

		if (va == 0) continue;

		if (leak) {
			IOSurface_set_ranges(surface, 0);
			IOSurface_set_rangeCount(surface, 0);
		}

		return va + (allocSize - size);
	}

	return 0;
}

int IOSurface_kalloc_global(uint64_t *addr, uint64_t size)
{
	uint64_t alloc = 0;
	if (@available(iOS 16.0, *)) {
		alloc = IOSurface_kalloc_16up(size, true);
	}
	else {
		alloc = IOSurface_kalloc_15(size, true);
	}

	if (alloc != 0) {
		*addr = alloc;
		return 0;
	}
	return -1;
}

int IOSurface_kalloc_local(uint64_t *addr, uint64_t size)
{
	uint64_t alloc = 0;
	if (@available(iOS 16.0, *)) {
		alloc = IOSurface_kalloc_16up(size, false);
	}
	else {
		alloc = IOSurface_kalloc_15(size, false);
	}
	if (alloc != 0) {
		*addr = alloc;
		return 0;
	}
	return -1;
}

void libjailbreak_IOSurface_primitives_init(void)
{
	IOSurfaceRef surfaceRef = IOSurfaceCreate((__bridge CFDictionaryRef)@{
		(__bridge NSString *)kIOSurfaceWidth : @120,
		(__bridge NSString *)kIOSurfaceHeight : @120,
		(__bridge NSString *)kIOSurfaceBytesPerElement : @4,
	});
	if (!surfaceRef) {
		char execPath[PATH_MAX];
		uint32_t execPathSize = PATH_MAX;
		_NSGetExecutablePath(execPath, &execPathSize);
		printf("Failed to initialize IOSurface primitives, add \"IOSurfaceRootUserClient\" to the \"com.apple.security.exception.iokit-user-client-class\" dictionary of the entitlements from \"%s\" to fix this. Due to this, the kalloc, kmap and kcall primitives will not work.\n", execPath);
		return;
	}
	CFRelease(surfaceRef);

	gPrimitives.kmap = IOSurface_map;
	gPrimitives.kalloc_global = IOSurface_kalloc_global;
	gPrimitives.kalloc_local  = IOSurface_kalloc_local;
}