#import "MNDownloadResumeBridge.h"

NSURLSessionDownloadTask * _Nullable MNURLSessionDownloadTaskWithResumeData(
    NSURLSession *session,
    NSData *resumeData
) {
    @try {
        return [session downloadTaskWithResumeData:resumeData];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}
