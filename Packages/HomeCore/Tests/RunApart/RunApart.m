// Keeps every run of Core's tests apart from any other run, and from the person whose Mac it is.
//
// Under `swift test`, UserDefaults.standard is one store shared by every run and every project on the Mac,
// and Application Support is the person's own, so two runs at the same time made each other fail. This file
// runs when the test bundle is loaded, before any test and before any of the app's code has asked for its
// settings, and gives the process a temporary home of its own with the settings in it. Nothing is locked
// and nothing is shared, so a killed run can't hold up another; all it leaves is its temporary folder.
//
// Only the test target uses it. Nothing here is in the app.

#import "RunApart.h"
#import <objc/runtime.h>

static NSString *home;

NSString *const RunApartHome(void) { return home; }

/// Where a settings store is kept in this run. A full path is used as it is (it must not be in
/// Library/Preferences: macOS takes such a path for the person's own). Apple's own stores stay theirs.
static NSString *apart(NSString *name) {
    if (!name || name.isAbsolutePath || [name hasPrefix:@"com.apple."]) return name;
    return [home stringByAppendingFormat:@"/Settings/%@", name];
}

static void removeHome(void) {
    @autoreleasepool { [NSFileManager.defaultManager removeItemAtPath:home error:nil]; }
}

__attribute__((constructor)) static void runApart(void) {
    @autoreleasepool {
        char folder[PATH_MAX];
        snprintf(folder, sizeof folder, "%sindigo-core-tests-XXXXXX", NSTemporaryDirectory().fileSystemRepresentation);
        if (!mkdtemp(folder) || setenv("CFFIXED_USER_HOME", folder, 1) != 0) {
            fprintf(stderr, "RunApart: no folder for this run’s settings; stopping instead of using the shared ones\n");
            abort();
        }
        home = [NSString stringWithUTF8String:folder];
        [NSFileManager.defaultManager createDirectoryAtPath:apart(@"") withIntermediateDirectories:YES attributes:nil error:nil];

        Class defaults = NSUserDefaults.class;
        Method named = class_getInstanceMethod(defaults, @selector(initWithSuiteName:));
        id (*initNamed)(id, SEL, NSString *) = (id (*)(id, SEL, NSString *))method_getImplementation(named);
        NSUserDefaults *own = initNamed([NSUserDefaults alloc], @selector(initWithSuiteName:), apart(@"standard"));
        method_setImplementation(class_getClassMethod(defaults, @selector(standardUserDefaults)),
                                 imp_implementationWithBlock(^(Class _) { return own; }));
        method_setImplementation(named, imp_implementationWithBlock(^(id __unsafe_unretained store, NSString *name) {
            return initNamed(store, @selector(initWithSuiteName:), apart(name));
        }));
        Method removal = class_getInstanceMethod(defaults, @selector(removePersistentDomainForName:));
        void (*remove)(id, SEL, NSString *) = (void (*)(id, SEL, NSString *))method_getImplementation(removal);
        method_setImplementation(removal, imp_implementationWithBlock(^(id store, NSString *name) {
            remove(store, @selector(removePersistentDomainForName:), apart(name));
        }));
        atexit(removeHome);
    }
}
