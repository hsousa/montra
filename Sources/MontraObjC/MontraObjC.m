#import "MontraObjC.h"

AVAssetWriterInput *MontraVideoInput(NSDictionary<NSString *, id> *settings, NSString **reason) {
    @try {
        return [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:settings];
    } @catch (NSException *exception) {
        *reason = exception.reason ?: exception.name;
        return nil;
    }
}
