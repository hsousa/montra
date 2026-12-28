#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

/// An input for video of these settings. Nil when the encoder doesn't take them, with what it says in `reason`: AVFoundation throws an exception then, which Swift can't catch.
AVAssetWriterInput *_Nullable MontraVideoInput(NSDictionary<NSString *, id> *settings, NSString *_Nullable *_Nonnull reason);

NS_ASSUME_NONNULL_END
