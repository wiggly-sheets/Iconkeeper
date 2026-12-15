#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import "IconServicesBridge.h"

static void ensureFramework(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/PrivateFrameworks/IconServices.framework/IconServices", RTLD_NOW);
    });
}

static char *copyString(NSString *s) {
    return s ? strdup(s.UTF8String) : NULL;
}

char *isc_copy_bundle_icon_digest(const char *path) {
    if (!path) return NULL;
    ensureFramework();
    @autoreleasepool {
        Class c = NSClassFromString(@"ISBundleIcon");
        if (!c) return NULL;
        id icon = ((id(*)(id,SEL,id))objc_msgSend)(((id(*)(id,SEL))objc_msgSend)(c, sel_registerName("alloc")),
            sel_registerName("initWithBundleURL:"), [NSURL fileURLWithPath:[NSString stringWithUTF8String:path]]);
        if (!icon) return NULL;
        id dig = ((id(*)(id,SEL))objc_msgSend)(icon, sel_registerName("digest"));
        return copyString([dig description]);
    }
}

char *isc_copy_bundle_id_icon_digest(const char *bundleID) {
    if (!bundleID) return NULL;
    ensureFramework();
    @autoreleasepool {
        Class c = NSClassFromString(@"ISBundleIdentifierIcon");
        if (!c) return NULL;
        id icon = ((id(*)(id,SEL,id))objc_msgSend)(((id(*)(id,SEL))objc_msgSend)(c, sel_registerName("alloc")),
            sel_registerName("initWithBundleIdentifier:"), [NSString stringWithUTF8String:bundleID]);
        if (!icon) return NULL;
        id dig = ((id(*)(id,SEL))objc_msgSend)(icon, sel_registerName("digest"));
        return copyString([dig description]);
    }
}

char *isc_copy_store_unit_uuid(const void *bytes, size_t len) {
    if (!bytes || len == 0) return NULL;
    ensureFramework();
    @autoreleasepool {
        Class c = NSClassFromString(@"ISStoreUnit");
        if (!c) return NULL;
        NSData *d = [NSData dataWithBytes:bytes length:len];
        id unit = ((id(*)(id,SEL,id))objc_msgSend)(c, sel_registerName("storeUnitWithData:"), d);
        if (!unit) return NULL;
        id uid = ((id(*)(id,SEL))objc_msgSend)(unit, sel_registerName("UUID"));
        return copyString([uid description]);
    }
}

int isc_warm_icon_records(const char *path) {
    if (!path) return 0;
    ensureFramework();
    @autoreleasepool {
        Class bic = NSClassFromString(@"ISBundleIcon");
        Class idc = NSClassFromString(@"ISImageDescriptor");
        if (!bic || !idc) return 0;
        id icon = ((id(*)(id,SEL,id))objc_msgSend)(((id(*)(id,SEL))objc_msgSend)(bic, sel_registerName("alloc")),
            sel_registerName("initWithBundleURL:"), [NSURL fileURLWithPath:[NSString stringWithUTF8String:path]]);
        id descs = ((id(*)(id,SEL))objc_msgSend)(idc, sel_registerName("icnsImageDescriptors"));
        int n = 0;
        for (id d in descs) {
            CGImageRef cg = ((CGImageRef(*)(id,SEL,id))objc_msgSend)(icon, sel_registerName("CGImageForImageDescriptor:"), d);
            if (cg) { n++; CGImageRelease(cg); }
        }
        return n;
    }
}

void isc_free(char *p) { free(p); }
