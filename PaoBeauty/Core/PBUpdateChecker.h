#ifndef PAOBEAUTY_UPDATE_CHECKER_H
#define PAOBEAUTY_UPDATE_CHECKER_H

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const PBGitHubReleasesAPIURL;
FOUNDATION_EXPORT NSString * const PBGitHubReleasesPageURL;

@interface PBReleaseInfo : NSObject
@property (nonatomic, copy) NSString *tagName;
@property (nonatomic, copy) NSString *versionString;
@property (nonatomic, copy) NSString *releaseTitle;
@property (nonatomic, copy) NSString *releaseNotes;
@property (nonatomic, strong, nullable) NSURL *htmlURL;
@property (nonatomic, strong, nullable) NSURL *tarballURL;
@end

FOUNDATION_EXPORT NSString *PBCurrentBundleVersionString(NSBundle * _Nullable bundle);
FOUNDATION_EXPORT NSComparisonResult PBCompareVersionStrings(NSString *a, NSString *b);
FOUNDATION_EXPORT PBReleaseInfo * _Nullable PBParseGitHubReleaseJSON(NSData *data, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT void PBCheckLatestGitHubRelease(
    NSString *currentVersion,
    void (^completion)(PBReleaseInfo * _Nullable info, BOOL hasUpdate, NSError * _Nullable error));

NS_ASSUME_NONNULL_END

#endif /* PAOBEAUTY_UPDATE_CHECKER_H */
