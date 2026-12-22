#ifndef PAOBEAUTY_PRO_API_ACCESSING_H
#define PAOBEAUTY_PRO_API_ACCESSING_H

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Minimal clean-room ABI bridge declaration matching Apple PluginManager.framework (1.7.4).
@protocol PROAPIAccessing <NSObject>
- (nullable id)apiForProtocol:(Protocol *)apiProtocol;
@end

NS_ASSUME_NONNULL_END

#endif /* PAOBEAUTY_PRO_API_ACCESSING_H */
