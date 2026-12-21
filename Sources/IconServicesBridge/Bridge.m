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

char *isc_copy_appearance_descriptor_digests(void) {
    ensureFramework();
    @autoreleasepool {
        dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
        Class descClass = NSClassFromString(@"ISImageDescriptor");
        Class cfgClass = NSClassFromString(@"SLSIconAppearanceConfiguration");
        if (!descClass || !cfgClass) return NULL;
        SEL sFetch = sel_registerName("fetchCurrentIconAppearanceConfiguration");
        if (![cfgClass respondsToSelector:sFetch]) return NULL;
        const char *descSels[] = {
            "initWithSize:scale:", "setBackgroundStyle:", "setBackground:",
            "applyIconAppearanceConfiguration:", "digest", "appearance",
            "appearanceVariant", "tintColor", NULL
        };
        for (int i = 0; descSels[i]; i++) {
            if (![descClass instancesRespondToSelector:sel_registerName(descSels[i])]) return NULL;
        }
        const char *cfgSels[] = {
            "setAppearanceTheme:", "setIconAppearanceTheme:", "setIconTintColorName:", NULL
        };
        for (int i = 0; cfgSels[i]; i++) {
            if (![cfgClass instancesRespondToSelector:sel_registerName(cfgSels[i])]) return NULL;
        }
        id current = ((id(*)(id,SEL))objc_msgSend)(cfgClass, sFetch);
        if (!current) return NULL;
        NSMutableDictionary<NSString *, NSString *> *seen = [NSMutableDictionary dictionary];
        for (unsigned theme = 0; theme <= 8; theme++) {
            for (unsigned tint = 0; tint <= 10; tint++) {
                for (unsigned sysAppearance = 0; sysAppearance <= 1; sysAppearance++) {
                    for (unsigned scale = 1; scale <= 2; scale++) {
                        for (unsigned bs = 0; bs <= 1; bs++) {
                            unsigned bgMax = (scale == 2 && bs == 0) ? 1 : 0;
                            for (unsigned bg = 0; bg <= bgMax; bg++) {
                                id d = ((id(*)(id,SEL,CGSize,double))objc_msgSend)(
                                    ((id(*)(id,SEL))objc_msgSend)((id)descClass, sel_registerName("alloc")),
                                    sel_registerName("initWithSize:scale:"), (CGSize){128, 128}, (double)scale);
                                ((void(*)(id,SEL,unsigned long long))objc_msgSend)(d, sel_registerName("setBackgroundStyle:"), bs);
                                ((void(*)(id,SEL,unsigned long long))objc_msgSend)(d, sel_registerName("setBackground:"), bg);
                                id cfg = [current copy];
                                ((void(*)(id,SEL,unsigned))objc_msgSend)(cfg, sel_registerName("setAppearanceTheme:"), sysAppearance);
                                ((void(*)(id,SEL,unsigned))objc_msgSend)(cfg, sel_registerName("setIconAppearanceTheme:"), theme);
                                ((void(*)(id,SEL,unsigned))objc_msgSend)(cfg, sel_registerName("setIconTintColorName:"), tint);
                                ((void(*)(id,SEL,id))objc_msgSend)(d, sel_registerName("applyIconAppearanceConfiguration:"), cfg);
                                id dig = ((id(*)(id,SEL))objc_msgSend)(d, sel_registerName("digest"));
                                NSString *uuid = [[dig description] uppercaseString];
                                if (uuid.length > 0 && !seen[uuid]) {
                                    long long appearance = ((long long(*)(id,SEL))objc_msgSend)(d, sel_registerName("appearance"));
                                    long long variant = ((long long(*)(id,SEL))objc_msgSend)(d, sel_registerName("appearanceVariant"));
                                    id tintColor = ((id(*)(id,SEL))objc_msgSend)(d, sel_registerName("tintColor"));
                                    unsigned kind = tintColor ? 3 : (variant == 3 ? 2 : (appearance == 1 ? 1 : 0));
                                    seen[uuid] = [NSString stringWithFormat:@"%@\t%u\t%u\t%u", uuid, scale, kind, tint];
                                }
                                [d release];
                                [cfg release];
                            }
                        }
                    }
                }
            }
        }
        NSArray *keys = [[seen allKeys] sortedArrayUsingSelector:@selector(compare:)];
        NSMutableArray *lines = [NSMutableArray arrayWithCapacity:keys.count];
        for (NSString *k in keys) [lines addObject:seen[k]];
        return copyString([lines componentsJoinedByString:@"\n"]);
    }
}

char *isc_copy_appearance_signature(void) {
    ensureFramework();
    @autoreleasepool {
        dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
        Class cfgClass = NSClassFromString(@"SLSIconAppearanceConfiguration");
        if (!cfgClass) return NULL;
        SEL sFetch = sel_registerName("fetchCurrentIconAppearanceConfiguration");
        if (![cfgClass respondsToSelector:sFetch]) return NULL;
        id cur = ((id(*)(id,SEL))objc_msgSend)(cfgClass, sFetch);
        if (!cur) return NULL;
        unsigned iconTheme = ((unsigned(*)(id,SEL))objc_msgSend)(cur, sel_registerName("iconAppearanceTheme"));
        unsigned tint = ((unsigned(*)(id,SEL))objc_msgSend)(cur, sel_registerName("iconTintColorName"));
        unsigned appearance = ((unsigned(*)(id,SEL))objc_msgSend)(cur, sel_registerName("appearanceTheme"));
        NSMutableString *sig = [NSMutableString stringWithFormat:@"%u|%u|%u|", iconTheme, tint, appearance];
        id other = ((id(*)(id,SEL))objc_msgSend)(cur, sel_registerName("otherIconTintColor"));
        if (other) {
            CGColorRef cg = (CGColorRef)other;
            size_t n = CGColorGetNumberOfComponents(cg);
            const CGFloat *c = CGColorGetComponents(cg);
            for (size_t i = 0; i < n; i++) [sig appendFormat:@"%.6f,", c[i]];
        }
        return copyString(sig);
    }
}

void isc_free(char *p) { free(p); }
