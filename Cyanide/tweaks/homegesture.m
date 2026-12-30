//
//  homegesture.m
//  Cyanide
//
//  Enables iPhone X-style bottom-edge home-bar gestures in SpringBoard via
//  RemoteCall without touching MobileGestalt or BSPlatform status bar layout.
//

#import "homegesture.h"
#import "remote_objc.h"
#import "../LogTextView.h"

#import <Foundation/Foundation.h>
#import <stdio.h>
#import <stdlib.h>
#import <sys/sysctl.h>
#import <sys/time.h>

static uint64_t gHomeGestureEnabledMethod = 0;
static uint64_t gHomeGestureEnabledOriginalImp = 0;
static uint64_t gHomeGrabberEnabledMethod = 0;
static uint64_t gHomeGrabberEnabledOriginalImp = 0;
static bool gHomeGestureApplied = false;

static NSString *const kHomeGestureSessionKey = @"CyanideHomeGestureSession";

static uint64_t hg_boot_time(void)
{
    struct timeval bootTime = {0};
    size_t size = sizeof(bootTime);
    if (sysctlbyname("kern.boottime", &bootTime, &size, NULL, 0) != 0 || bootTime.tv_sec <= 0) {
        return 0;
    }
    return (uint64_t)bootTime.tv_sec;
}

static NSString *hg_hex(uint64_t value)
{
    return [NSString stringWithFormat:@"%llx", value];
}

static uint64_t hg_unhex(id value)
{
    return [value isKindOfClass:NSString.class] ? strtoull([value UTF8String], NULL, 16) : 0;
}

static uint64_t hg_instance_method(uint64_t cls, uint64_t sel)
{
    if (!r_is_objc_ptr(cls) || sel == 0) return 0;
    return r_dlsym_call(R_TIMEOUT, "class_getInstanceMethod",
                        cls, sel, 0, 0, 0, 0, 0, 0);
}

static void hg_save_session(void)
{
    int pid = remote_call_current_pid();
    if (pid <= 0) return;
    [NSUserDefaults.standardUserDefaults setObject:@{
        @"pid": @(pid),
        @"boot": @(hg_boot_time()),
        @"hgMethod": hg_hex(gHomeGestureEnabledMethod),
        @"hgImp": hg_hex(gHomeGestureEnabledOriginalImp),
        @"grabberMethod": hg_hex(gHomeGrabberEnabledMethod),
        @"grabberImp": hg_hex(gHomeGrabberEnabledOriginalImp),
    } forKey:kHomeGestureSessionKey];
}

static bool hg_load_matching_session(void)
{
    NSDictionary *saved = [NSUserDefaults.standardUserDefaults dictionaryForKey:kHomeGestureSessionKey];
    if (![saved isKindOfClass:NSDictionary.class]) return false;

    int currentPID = remote_call_current_pid();
    uint64_t currentBoot = hg_boot_time();
    if (currentPID <= 0 || currentBoot == 0 ||
        [saved[@"pid"] intValue] != currentPID ||
        [saved[@"boot"] unsignedLongLongValue] != currentBoot) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:kHomeGestureSessionKey];
        return false;
    }

    gHomeGestureEnabledMethod = hg_unhex(saved[@"hgMethod"]);
    gHomeGestureEnabledOriginalImp = hg_unhex(saved[@"hgImp"]);
    gHomeGrabberEnabledMethod = hg_unhex(saved[@"grabberMethod"]);
    gHomeGrabberEnabledOriginalImp = hg_unhex(saved[@"grabberImp"]);
    return (gHomeGestureEnabledMethod && gHomeGestureEnabledOriginalImp) ||
           (gHomeGrabberEnabledMethod && gHomeGrabberEnabledOriginalImp);
}

static void hg_restore_methods(void)
{
    if (gHomeGestureEnabledMethod && gHomeGestureEnabledOriginalImp) {
        r_dlsym_call(R_TIMEOUT, "method_setImplementation",
                     gHomeGestureEnabledMethod, gHomeGestureEnabledOriginalImp,
                     0, 0, 0, 0, 0, 0);
    }
    if (gHomeGrabberEnabledMethod && gHomeGrabberEnabledOriginalImp) {
        r_dlsym_call(R_TIMEOUT, "method_setImplementation",
                     gHomeGrabberEnabledMethod, gHomeGrabberEnabledOriginalImp,
                     0, 0, 0, 0, 0, 0);
    }
}

static uint64_t hg_find_yes_imp(void)
{
    // Borrow a SpringBoard-resident BOOL-returning IMP that returns YES.
    uint64_t coverSheetCls = r_class("SBCoverSheetWindow");
    uint64_t donorMethod = hg_instance_method(coverSheetCls, r_sel("_canShowWhileLocked"));
    if (!donorMethod) return 0;
    return r_dlsym_call(R_TIMEOUT, "method_getImplementation",
                        donorMethod, 0, 0, 0, 0, 0, 0, 0);
}

static void hg_set_domain_bool(const char *domainClsName, const char *setterName, bool value)
{
    uint64_t domainCls = r_class(domainClsName);
    if (!r_is_objc_ptr(domainCls) || !r_responds(domainCls, "rootSettings")) return;
    uint64_t rootSettings = r_msg2_main(domainCls, "rootSettings", 0, 0, 0, 0);
    if (r_is_objc_ptr(rootSettings) && r_responds(rootSettings, setterName)) {
        r_msg2_main(rootSettings, setterName, value ? 1 : 0, 0, 0, 0);
    }
}

bool homegesture_has_state(void)
{
    return gHomeGestureApplied ||
           [NSUserDefaults.standardUserDefaults dictionaryForKey:kHomeGestureSessionKey] != nil;
}

void homegesture_forget_remote_state(void)
{
    gHomeGestureEnabledMethod = 0;
    gHomeGestureEnabledOriginalImp = 0;
    gHomeGrabberEnabledMethod = 0;
    gHomeGrabberEnabledOriginalImp = 0;
    gHomeGestureApplied = false;
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kHomeGestureSessionKey];
}

bool homegesture_apply_in_session(void)
{
    if (remote_call_current_pid() <= 0) {
        log_user("[HOME-GESTURE] SpringBoard RemoteCall session is not ready.\n");
        return false;
    }

    if (gHomeGestureApplied) {
        return true;
    }

    uint64_t donorImp = hg_find_yes_imp();
    uint64_t hgSettingsCls = r_class("SBHomeGestureSettings");
    if (!donorImp || !r_is_objc_ptr(hgSettingsCls)) {
        log_user("[HOME-GESTURE] Unsupported SpringBoard build: SBHomeGestureSettings or YES donor missing.\n");
        return false;
    }

    uint64_t hgSel = r_sel("isHomeGestureEnabled");
    uint64_t hgMethod = hg_instance_method(hgSettingsCls, hgSel);
    if (!hgMethod) {
        log_user("[HOME-GESTURE] Missing -[SBHomeGestureSettings isHomeGestureEnabled] on this iOS build.\n");
        return false;
    }

    uint64_t hgOrigImp = r_dlsym_call(R_TIMEOUT, "method_getImplementation",
                                      hgMethod, 0, 0, 0, 0, 0, 0, 0);
    if (!hgOrigImp) {
        log_user("[HOME-GESTURE] Failed to read original IMP for isHomeGestureEnabled.\n");
        return false;
    }

    uint64_t oldImp = r_dlsym_call(R_TIMEOUT, "method_setImplementation",
                                   hgMethod, donorImp, 0, 0, 0, 0, 0, 0);
    if (!oldImp) {
        log_user("[HOME-GESTURE] method_setImplementation failed on SBHomeGestureSettings.\n");
        return false;
    }

    gHomeGestureEnabledMethod = hgMethod;
    gHomeGestureEnabledOriginalImp = hgOrigImp;

    // Optional: also enable SBFHomeGrabberSettings if present on this build.
    uint64_t grabberCls = r_class("SBFHomeGrabberSettings");
    if (r_is_objc_ptr(grabberCls)) {
        uint64_t gMethod = hg_instance_method(grabberCls, r_sel("isEnabled"));
        if (gMethod) {
            uint64_t gOrig = r_dlsym_call(R_TIMEOUT, "method_getImplementation",
                                          gMethod, 0, 0, 0, 0, 0, 0, 0);
            if (gOrig && r_dlsym_call(R_TIMEOUT, "method_setImplementation",
                                      gMethod, donorImp, 0, 0, 0, 0, 0, 0)) {
                gHomeGrabberEnabledMethod = gMethod;
                gHomeGrabberEnabledOriginalImp = gOrig;
            }
        }
    }

    // Update live PTSettings singletons so SpringBoard picks up the change immediately.
    hg_set_domain_bool("SBHomeGestureDomain", "setHomeGestureEnabled:", true);
    hg_set_domain_bool("SBFHomeGrabberDomain", "setEnabled:", true);

    gHomeGestureApplied = true;
    hg_save_session();
    log_user("[HOME-GESTURE] Enabled SpringBoard home-bar gestures (status bar untouched).\n");
    return true;
}

bool homegesture_stop_in_session(void)
{
    if (remote_call_current_pid() <= 0) {
        return false;
    }

    if (!gHomeGestureApplied && !hg_load_matching_session()) {
        return true;
    }

    hg_restore_methods();
    hg_set_domain_bool("SBHomeGestureDomain", "setHomeGestureEnabled:", false);
    hg_set_domain_bool("SBFHomeGrabberDomain", "setEnabled:", false);

    homegesture_forget_remote_state();
    log_user("[HOME-GESTURE] Restored stock home-button behavior.\n");
    return true;
}
