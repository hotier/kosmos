#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// URLSession may raise NSInvalidArgumentException for stale or malformed resume data.
/// Catch that exception at the Objective-C boundary so Swift can safely discard the data.
FOUNDATION_EXPORT NSURLSessionDownloadTask * _Nullable MNURLSessionDownloadTaskWithResumeData(
    NSURLSession *session,
    NSData *resumeData
);

NS_ASSUME_NONNULL_END
