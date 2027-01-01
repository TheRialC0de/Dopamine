//
//  DODebugLogView.m
//  Dopamine
//
//  Created by tomt000 on 23/01/2024.
//

#import "DODebugLogView.h"

// The debug view is only a live tail; the complete transcript is kept in
// DOUIManager.logRecord and, for Terminus, in Documents/krw-probe.txt.
// Replacing the whole UITextView text on every line is O(n^2) and freezes the
// main thread once the jailbreak has emitted a few thousand verbose lines.
static const NSUInteger kDODebugLogMaxCharacters = 32 * 1024;
static const NSTimeInterval kDODebugLogFlushInterval = 0.1;

@interface DODebugLogView ()
@property (nonatomic, strong) NSMutableString *displayText;
@property (nonatomic, assign) BOOL flushScheduled;
@end

@implementation DODebugLogView

-(id)init
{
    if (self = [super init])
    {
        self.displayText = [NSMutableString string];
        self.textView = [[UITextView alloc] init];
        self.textView.translatesAutoresizingMaskIntoConstraints = NO;
        self.textView.backgroundColor = [UIColor clearColor];
        self.textView.textColor = [UIColor whiteColor];
        self.textView.font = [UIFont systemFontOfSize:14];
        self.textView.editable = NO;
        self.textView.scrollEnabled = YES;
        self.textView.textContainerInset = UIEdgeInsetsMake(0, 15, 15, 15);
        self.textView.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];

        [self addSubview:self.textView];

        [NSLayoutConstraint activateConstraints:@[
            [self.textView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [self.textView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [self.textView.topAnchor constraintEqualToAnchor:self.topAnchor constant:65],
            [self.textView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        ]];        
        
        self.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.7];
    }
    return self;
}

- (void)scheduleFlush
{
    if (self.flushScheduled) {
        return;
    }
    self.flushScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kDODebugLogFlushInterval * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        DODebugLogView *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        strongSelf.flushScheduled = NO;
        [strongSelf flushDisplayText];
    });
}

- (void)flushDisplayText
{
    self.textView.text = self.displayText;
    [UIView performWithoutAnimation:^{
        [self.textView scrollRangeToVisible:NSMakeRange(self.textView.text.length, 0)];
    }];
}

-(void)showLog:(NSString *)log
{
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showLog:log];
        });
        return;
    }

    @autoreleasepool {
        [self.displayText appendFormat:@"> %@\n", log ?: @""];
        if (self.displayText.length > kDODebugLogMaxCharacters) {
            NSUInteger cut = self.displayText.length - kDODebugLogMaxCharacters;
            NSRange newline = [self.displayText rangeOfString:@"\n"
                                                       options:0
                                                         range:NSMakeRange(cut, self.displayText.length - cut)];
            if (newline.location != NSNotFound) {
                cut = newline.location + 1;
            }
            [self.displayText deleteCharactersInRange:NSMakeRange(0, cut)];
            if (self.displayText.length > kDODebugLogMaxCharacters) {
                [self.displayText deleteCharactersInRange:NSMakeRange(0, self.displayText.length - kDODebugLogMaxCharacters)];
            }
        }
        [self scheduleFlush];
    }
}

-(void)didComplete
{

}


@end
