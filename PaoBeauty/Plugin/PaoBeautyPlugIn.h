#ifndef PAOBEAUTY_PLUGIN_H
#define PAOBEAUTY_PLUGIN_H

#import <Foundation/Foundation.h>
#import <FxPlug/FxPlugSDK.h>
#import "PBParameters.h"

NS_ASSUME_NONNULL_BEGIN

@interface PaoBeautyPlugIn : NSObject <FxTileableEffect>
@property (nonatomic, assign, nullable) id<PROAPIAccessing> apiManager;
- (void)checkForUpdatesAndLaunch;
@end

NS_ASSUME_NONNULL_END

#endif /* PAOBEAUTY_PLUGIN_H */
