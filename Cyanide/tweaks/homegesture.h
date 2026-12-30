//
//  homegesture.h
//  Cyanide
//
//  Enables iPhone X-style bottom-edge home-bar gestures in SpringBoard via
//  RemoteCall without changing MobileGestalt ArtworkDeviceSubType (preserving
//  the stock non-notched status bar on Home-button iPhones like iPhone SE 2020).
//

#ifndef homegesture_h
#define homegesture_h

#import <stdbool.h>

bool homegesture_apply_in_session(void);
bool homegesture_has_state(void);
bool homegesture_stop_in_session(void);
void homegesture_forget_remote_state(void);

#endif /* homegesture_h */
