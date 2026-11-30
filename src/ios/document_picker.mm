#include "document_picker.h"

#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cstring>
#include <memory>
#include <string>

namespace
{

// Security-scoped files picked this run; released when the app exits.
NSMutableArray<NSURL*>* gScopedUrls;

NSURL* documentsUrl()
{
    return [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
}

void pumpRunLoop(CFTimeInterval seconds)
{
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, seconds, true);
}

// A presenter that exists before the game's own window does.
UIViewController* presenter()
{
    static UIWindow* window;
    for (UIScene* scene in UIApplication.sharedApplication.connectedScenes)
    {
        if (![scene isKindOfClass:UIWindowScene.class])
        {
            continue;
        }
        UIWindowScene* windowScene = (UIWindowScene*)scene;
        for (UIWindow* candidate in windowScene.windows)
        {
            if (candidate.isKeyWindow && candidate.rootViewController)
            {
                UIViewController* top = candidate.rootViewController;
                while (top.presentedViewController)
                {
                    top = top.presentedViewController;
                }
                return top;
            }
        }
        if (!window)
        {
            window                    = [[UIWindow alloc] initWithWindowScene:windowScene];
            window.rootViewController = [UIViewController new];
            window.windowLevel        = UIWindowLevelAlert;
            [window makeKeyAndVisible];
        }
        return window.rootViewController;
    }
    return nil;
}

// Copies with a fixed buffer, so a large file never sits in memory or in the
// address space whole.
bool copyFile(const char* from, const char* to, unsigned long long& done, unsigned long long total)
{
    const int in = open(from, O_RDONLY);
    if (in < 0)
    {
        return false;
    }
    const int out = open(to, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (out < 0)
    {
        close(in);
        return false;
    }
    constexpr size_t        kChunk = 4u << 20;
    std::unique_ptr<char[]> buffer(new char[kChunk]);
    bool                    ok = true;
    for (;;)
    {
        const ssize_t got = read(in, buffer.get(), kChunk);
        if (got == 0)
        {
            break;
        }
        if (got < 0 || write(out, buffer.get(), static_cast<size_t>(got)) != got)
        {
            ok = false;
            break;
        }
        done += static_cast<unsigned long long>(got);
        if (total)
        {
            rerevved_ios_progress_update(static_cast<double>(done) / static_cast<double>(total), nullptr);
        }
    }
    close(in);
    ok = close(out) == 0 && ok;
    return ok;
}

// Replaces Documents/game with a copy of the picked folder.
NSURL* copyFolderToGame(NSURL* source)
{
    NSFileManager* files  = NSFileManager.defaultManager;
    NSURL*         target = [documentsUrl() URLByAppendingPathComponent:@"game" isDirectory:YES];
    if ([source.URLByStandardizingPath isEqual:target.URLByStandardizingPath])
    {
        return target;
    }

    unsigned long long     total = 0;
    NSDirectoryEnumerator* sizes = [files enumeratorAtURL:source
                               includingPropertiesForKeys:@[ NSURLFileSizeKey, NSURLIsDirectoryKey ]
                                                  options:0
                                             errorHandler:nil];
    for (NSURL* item in sizes)
    {
        NSNumber* size = nil;
        [item getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
        total += size.unsignedLongLongValue;
    }

    [files removeItemAtURL:target error:nil];
    [files createDirectoryAtURL:target withIntermediateDirectories:YES attributes:nil error:nil];
    rerevved_ios_keep_awake(1);
    rerevved_ios_progress_begin("Copying the game folder");
    unsigned long long     done  = 0;
    bool                   ok    = true;
    NSString*              root  = source.path;
    NSDirectoryEnumerator* items = [files enumeratorAtURL:source
                               includingPropertiesForKeys:@[ NSURLIsDirectoryKey ]
                                                  options:0
                                             errorHandler:nil];
    for (NSURL* item in items)
    {
        NSString* relative = [item.path substringFromIndex:root.length];
        NSURL*    copy     = [target URLByAppendingPathComponent:relative];
        NSNumber* isFolder = nil;
        [item getResourceValue:&isFolder forKey:NSURLIsDirectoryKey error:nil];
        if (isFolder.boolValue)
        {
            ok = [files createDirectoryAtURL:copy withIntermediateDirectories:YES attributes:nil error:nil];
        }
        else
        {
            ok = copyFile(item.fileSystemRepresentation, copy.fileSystemRepresentation, done, total);
        }
        if (!ok)
        {
            break;
        }
    }
    rerevved_ios_progress_end();
    rerevved_ios_keep_awake(0);
    return ok ? target : nil;
}

UIAlertController* gProgress;
UIProgressView*    gProgressBar;

} // namespace

@interface RerevvedPickerDelegate : NSObject <UIDocumentPickerDelegate>
@property(nonatomic) BOOL           done;
@property(nonatomic, strong) NSURL* picked;
@end

@implementation RerevvedPickerDelegate
- (void)documentPicker:(UIDocumentPickerViewController*)controller didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls
{
    self.picked = urls.firstObject;
    self.done   = YES;
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController*)controller
{
    self.done = YES;
}
@end

int rerevved_ios_pick_path(int kind, char* out, size_t capacity)
{
    if (!out || capacity == 0)
    {
        return 0;
    }
    out[0]                     = '\0';
    UIViewController* parent   = presenter();
    if (!parent)
    {
        return 0;
    }
    NSArray<UTType*>* types    = kind == kRerevvedIosPickFolder ? @[ UTTypeFolder ] : @[ UTTypeItem ];
    // In place, not as a copy: the system would otherwise duplicate a 7 GB image.
    auto* picker               = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:NO];
    picker.directoryURL        = documentsUrl();
    picker.allowsMultipleSelection = NO;
    auto* delegate             = [RerevvedPickerDelegate new];
    picker.delegate            = delegate;
    [parent presentViewController:picker animated:YES completion:nil];
    while (!delegate.done)
    {
        pumpRunLoop(0.05);
    }
    NSURL* url = delegate.picked;
    if (!url)
    {
        return 0;
    }

    const BOOL scoped = [url startAccessingSecurityScopedResource];
    if (kind == kRerevvedIosPickFolder)
    {
        url = copyFolderToGame(url);
        if (scoped)
        {
            [delegate.picked stopAccessingSecurityScopedResource];
        }
    }
    else if (scoped)
    {
        // The selector reads the file after this returns, possibly for minutes.
        if (!gScopedUrls)
        {
            gScopedUrls = [NSMutableArray new];
            [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillTerminateNotification
                                                            object:nil
                                                             queue:nil
                                                        usingBlock:^(NSNotification*) {
                                                          for (NSURL* held in gScopedUrls)
                                                          {
                                                              [held stopAccessingSecurityScopedResource];
                                                          }
                                                        }];
        }
        [gScopedUrls addObject:url];
    }
    if (!url)
    {
        return 0;
    }
    const char* path = url.fileSystemRepresentation;
    if (std::strlen(path) >= capacity)
    {
        return 0;
    }
    std::strcpy(out, path);
    return 1;
}

void rerevved_ios_keep_awake(int awake)
{
    UIApplication.sharedApplication.idleTimerDisabled = awake ? YES : NO;
}

void rerevved_ios_progress_begin(const char* title)
{
    UIViewController* parent = presenter();
    if (!parent || gProgress)
    {
        return;
    }
    gProgress    = [UIAlertController alertControllerWithTitle:[NSString stringWithUTF8String:title ? title : ""]
                                                    message:@"\n"
                                             preferredStyle:UIAlertControllerStyleAlert];
    gProgressBar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    gProgressBar.translatesAutoresizingMaskIntoConstraints = NO;
    [gProgress.view addSubview:gProgressBar];
    [NSLayoutConstraint activateConstraints:@[
        [gProgressBar.leadingAnchor constraintEqualToAnchor:gProgress.view.leadingAnchor constant:20],
        [gProgressBar.trailingAnchor constraintEqualToAnchor:gProgress.view.trailingAnchor constant:-20],
        [gProgressBar.bottomAnchor constraintEqualToAnchor:gProgress.view.bottomAnchor constant:-20],
    ]];
    [parent presentViewController:gProgress animated:NO completion:nil];
    pumpRunLoop(0.05);
}

void rerevved_ios_progress_update(double fraction, const char* detail)
{
    if (!gProgress)
    {
        return;
    }
    static CFAbsoluteTime last;
    const CFAbsoluteTime  now = CFAbsoluteTimeGetCurrent();
    if (now - last < 0.1 && fraction < 1.0)
    {
        return;
    }
    last = now;
    if (fraction >= 0.0)
    {
        gProgressBar.progress = static_cast<float>(fraction);
    }
    gProgress.message = detail ? [NSString stringWithFormat:@"%s\n", detail]
                               : [NSString stringWithFormat:@"%d%%\n", static_cast<int>(fraction * 100.0)];
    pumpRunLoop(0);
}

void rerevved_ios_progress_end(void)
{
    if (!gProgress)
    {
        return;
    }
    [gProgress dismissViewControllerAnimated:NO completion:nil];
    gProgress    = nil;
    gProgressBar = nil;
    pumpRunLoop(0.05);
}
