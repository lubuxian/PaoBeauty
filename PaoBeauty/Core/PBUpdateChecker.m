#import "PBUpdateChecker.h"

NSString * const PBGitHubReleasesAPIURL  = @"https://api.github.com/repos/lubuxian/PaoBeauty/releases/latest";
NSString * const PBGitHubReleasesPageURL = @"https://github.com/lubuxian/PaoBeauty/releases";

@implementation PBReleaseInfo
@end

static NSString *PBStripVersionPrefix(NSString *raw) {
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while (trimmed.length > 0 && ([trimmed hasPrefix:@"v"] || [trimmed hasPrefix:@"V"])) {
        trimmed = [trimmed substringFromIndex:1];
    }
    NSRange dashRange = [trimmed rangeOfString:@"-"];
    if (dashRange.location != NSNotFound) {
        trimmed = [trimmed substringToIndex:dashRange.location];
    }
    return trimmed;
}

NSString *PBCurrentBundleVersionString(NSBundle * _Nullable bundle) {
    NSBundle *target = bundle ?: [NSBundle mainBundle];
    NSString *ver = target.infoDictionary[@"CFBundleShortVersionString"];
    if ([ver isKindOfClass:[NSString class]] && ver.length > 0) {
        return ver;
    }
    return @"1.0.2";
}

NSComparisonResult PBCompareVersionStrings(NSString *a, NSString *b) {
    NSString *cleanA = PBStripVersionPrefix(a ?: @"");
    NSString *cleanB = PBStripVersionPrefix(b ?: @"");
    NSArray<NSString *> *partsA = [cleanA componentsSeparatedByString:@"."];
    NSArray<NSString *> *partsB = [cleanB componentsSeparatedByString:@"."];
    NSUInteger count = MAX(partsA.count, partsB.count);

    for (NSUInteger i = 0; i < count; i++) {
        NSInteger valA = (i < partsA.count) ? partsA[i].integerValue : 0;
        NSInteger valB = (i < partsB.count) ? partsB[i].integerValue : 0;
        if (valA < valB) return NSOrderedAscending;
        if (valA > valB) return NSOrderedDescending;
    }
    return NSOrderedSame;
}

PBReleaseInfo * _Nullable PBParseGitHubReleaseJSON(NSData *data, NSError * _Nullable * _Nullable error) {
    if (!data || data.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.cosmosfilm.paobeauty.updater"
                                         code:-1
                                     userInfo:@{NSLocalizedDescriptionKey: @"Empty GitHub release response."}];
        }
        return nil;
    }

    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:error];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        if (error && !*error) {
            *error = [NSError errorWithDomain:@"com.cosmosfilm.paobeauty.updater"
                                         code:-2
                                     userInfo:@{NSLocalizedDescriptionKey: @"Invalid GitHub release JSON format."}];
        }
        return nil;
    }

    NSDictionary *dict = (NSDictionary *)obj;
    NSString *tag = [dict[@"tag_name"] isKindOfClass:[NSString class]] ? dict[@"tag_name"] : @"";
    if (tag.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.cosmosfilm.paobeauty.updater"
                                         code:-3
                                     userInfo:@{NSLocalizedDescriptionKey: @"GitHub release JSON missing tag_name."}];
        }
        return nil;
    }

    PBReleaseInfo *info = [[PBReleaseInfo alloc] init];
    info.tagName = tag;
    info.versionString = PBStripVersionPrefix(tag);
    info.releaseTitle = [dict[@"name"] isKindOfClass:[NSString class]] ? dict[@"name"] : tag;
    info.releaseNotes = [dict[@"body"] isKindOfClass:[NSString class]] ? dict[@"body"] : @"";

    NSString *htmlStr = [dict[@"html_url"] isKindOfClass:[NSString class]] ? dict[@"html_url"] : PBGitHubReleasesPageURL;
    info.htmlURL = [NSURL URLWithString:htmlStr];

    NSString *tarStr = [dict[@"tarball_url"] isKindOfClass:[NSString class]] ? dict[@"tarball_url"] : @"";
    if (tarStr.length == 0) {
        tarStr = [NSString stringWithFormat:@"https://github.com/lubuxian/PaoBeauty/archive/refs/tags/%@.tar.gz", tag];
    }
    info.tarballURL = [NSURL URLWithString:tarStr];
    return info;
}

void PBCheckLatestGitHubRelease(
    NSString *currentVersion,
    void (^completion)(PBReleaseInfo * _Nullable info, BOOL hasUpdate, NSError * _Nullable error)) {
    NSURL *url = [NSURL URLWithString:PBGitHubReleasesAPIURL];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                   timeoutInterval:8.0];
    req.HTTPMethod = @"GET";
    [req setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [req setValue:[NSString stringWithFormat:@"PaoBeauty/%@", currentVersion ?: @"1.0.2"]
forHTTPHeaderField:@"User-Agent"];

    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
                                                                 completionHandler:^(NSData * _Nullable data,
                                                                                     NSURLResponse * _Nullable response,
                                                                                     NSError * _Nullable error) {
        if (error) {
            if (completion) completion(nil, NO, error);
            return;
        }
        NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
        if (http && (http.statusCode < 200 || http.statusCode >= 300)) {
            NSError *statusErr = [NSError errorWithDomain:@"com.cosmosfilm.paobeauty.updater"
                                                     code:http.statusCode
                                                 userInfo:@{NSLocalizedDescriptionKey:
                                                                [NSString stringWithFormat:@"GitHub API HTTP %ld", (long)http.statusCode]}];
            if (completion) completion(nil, NO, statusErr);
            return;
        }
        NSError *parseErr = nil;
        PBReleaseInfo *info = PBParseGitHubReleaseJSON(data, &parseErr);
        if (!info) {
            if (completion) completion(nil, NO, parseErr);
            return;
        }
        BOOL hasUpdate = (PBCompareVersionStrings(info.versionString, currentVersion) == NSOrderedDescending);
        if (completion) completion(info, hasUpdate, nil);
    }];
    [task resume];
}
