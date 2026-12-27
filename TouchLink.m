// SPDX-License-Identifier: GPL-3.0-only
// macOS display binding for the iDream USB panel. No event taps, network,
// launch items, saved identifiers, virtual-device creation or privileged code.
// See meganemura/touchbind for the service matching technique and
// kduma-OSS/SWIFT-Virtual-Touch-Driver for the hand report experiments.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/IOKitLib.h>

static IONotificationPortRef port;
static io_iterator_t found, gone;
static dispatch_queue_t queue;
static NSString *displayID;
static uint64_t panel;
static NSStatusItem *item;
static NSWindow *window;
static NSTextField *headline, *note, *test;
static BOOL assigned;
static int taps;

static int number(io_service_t device, CFStringRef key) {
    id value = CFBridgingRelease(IORegistryEntryCreateCFProperty(device,key,NULL,0));
    return [value isKindOfClass:[NSNumber class]] ? [value intValue] : -1;
}
static BOOL ours(io_service_t service) {
    return number(service,CFSTR("VendorID")) == 0x1209 &&
           number(service,CFSTR("ProductID")) == 0x2770 &&
           number(service,CFSTR("PrimaryUsagePage")) == 13 &&
           number(service,CFSTR("PrimaryUsage")) == 4;
}
static void show(NSString *title, NSString *detail, BOOL ok) {
    dispatch_async(dispatch_get_main_queue(), ^{
        assigned=ok;
        headline.stringValue=title;
        note.stringValue=detail;
        item.button.toolTip=title;
        item.button.title=ok ? @"Touch •" : @"Touch";
        if (!ok) test.stringValue=@"Tap here with two fingers";
    });
}
static void waiting(void) {
    show(@"Waiting for the USB panel",
         @"Choose the drawing hand in the iDream toolbar. If it is selected already, switch to the pointer for two seconds, then select the hand again.",NO);
}
static void matched(void *ref, io_iterator_t it) {
    @autoreleasepool {
        io_service_t service;
        while ((service=IOIteratorNext(it))) {
            uint64_t rid=0;
            IORegistryEntryGetRegistryEntryID(service,&rid);
            if (it==gone) {
                if (rid && rid==panel) { panel=0; waiting(); }
            } else if (ours(service)) {
                panel=rid;
                if (!displayID.length) {
                    show(@"No display found",@"Reopen Touch Link after the Mac desktop appears.",NO);
                } else {
                    kern_return_t result=IORegistryEntrySetCFProperty(service,CFSTR("displayUUID"),(__bridge CFStringRef)displayID);
                    if (result == KERN_SUCCESS) {
                        show(@"Display mapping written",@"Try the two-finger test below, then pinch in a photo. If touch is inactive, switch to the pointer for two seconds and back to the drawing hand.",YES);
                    } else {
                        show(@"Display mapping refused",[NSString stringWithFormat:@"macOS returned 0x%08x. Return to Direct Touch Pointer in iDream and keep the current security settings.",(unsigned)result],NO);
                    }
                }
            }
            IOObjectRelease(service);
        }
    }
}
static NSTextField *label(NSString *text, CGFloat y, CGFloat height, CGFloat size, BOOL bold) {
    NSTextField *f=[NSTextField wrappingLabelWithString:text];
    f.frame=NSMakeRect(24,y,396,height);
    f.font=[NSFont systemFontOfSize:size weight:bold ? NSFontWeightSemibold : NSFontWeightRegular];
    f.textColor=bold ? NSColor.labelColor : NSColor.secondaryLabelColor;
    [window.contentView addSubview:f];
    return f;
}
@interface TouchLink : NSObject <NSApplicationDelegate>
@end
@implementation TouchLink
- (void)open:(id)sender {
    [NSApp activateIgnoringOtherApps:YES];
    [window makeKeyAndOrderFront:nil];
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)has {
    [self open:nil]; return YES;
}
- (void)checkTouch:(NSClickGestureRecognizer *)gesture {
    if (gesture.state==NSGestureRecognizerStateEnded) {
        ++taps;
        test.stringValue=[NSString stringWithFormat:@"Direct two-finger taps detected   %d",taps];
        if (assigned) headline.stringValue=@"Native touch detected";
    }
}
- (void)applicationDidFinishLaunching:(NSNotification *)n {
    window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,444,300)
              styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable
              backing:NSBackingStoreBuffered defer:NO];
    window.title=@"Touch Link";
    window.releasedWhenClosed=NO;
    [window center];
    headline=label(@"Looking for your panel…",231,40,21,YES);
    note=label(@"",134,93,14,NO);
    NSView *pad=[[NSView alloc] initWithFrame:NSMakeRect(24,66,396,66)];
    pad.wantsLayer=YES;
    pad.layer.backgroundColor=[NSColor.controlAccentColor colorWithAlphaComponent:0.14].CGColor;
    pad.layer.cornerRadius=12;
    [window.contentView addSubview:pad];
    test=[NSTextField labelWithString:@"Tap here with two fingers"];
    test.frame=NSMakeRect(4,21,388,24);
    test.alignment=NSTextAlignmentCenter;
    test.font=[NSFont systemFontOfSize:15 weight:NSFontWeightMedium];
    [pad addSubview:test];
    NSClickGestureRecognizer *g=[[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(checkTouch:)];
    if ([g respondsToSelector:NSSelectorFromString(@"setNumberOfTouchesRequired:")]) {
        [g setValue:@2 forKey:@"numberOfTouchesRequired"];
        [pad addGestureRecognizer:g];
    } else {
        test.stringValue=@"Two-finger test requires macOS 27";
    }
    g.allowedTouchTypes=NSTouchTypeMaskDirect;
    label(@"Close this window to keep Touch Link in the menu bar. Use Touch → Quit to stop listening for a panel.",11,42,12,NO);
    item=[NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    item.button.title=@"Touch";
    NSMenu *menu=[NSMenu new];
    NSMenuItem *open=[menu addItemWithTitle:@"Show Touch Link" action:@selector(open:) keyEquivalent:@""];
    open.target=self;
    [menu addItemWithTitle:@"Quit Touch Link" action:@selector(terminate:) keyEquivalent:@"q"];
    item.menu=menu;
    [self open:nil];
    CFUUIDRef uuid=CGDisplayCreateUUIDFromDisplayID(CGMainDisplayID());
    if(uuid) {
        displayID=CFBridgingRelease(CFUUIDCreateString(NULL,uuid));
        CFRelease(uuid);
    }
    queue=dispatch_queue_create("TouchLink.display",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INTERACTIVE,0));
    port=IONotificationPortCreate(kIOMainPortDefault);
    if (!port) {show(@"Service unavailable",@"Return to Direct Touch Pointer.",NO);return;}
    IONotificationPortSetDispatchQueue(port,queue);
    dispatch_async(queue,^{
        waiting();
        kern_return_t r=IOServiceAddMatchingNotification(port,kIOTerminatedNotification,
              IOServiceMatching("AppleUserHIDEventService"),matched,NULL,&gone);
        if(r==KERN_SUCCESS)matched(NULL,gone);
        r=IOServiceAddMatchingNotification(port,kIOFirstMatchNotification,
              IOServiceMatching("AppleUserHIDEventService"),matched,NULL,&found);
        if(r==KERN_SUCCESS)matched(NULL,found);
        else show(@"Could not monitor the panel",@"Return to Direct Touch Pointer. No security changes are needed.",NO);
    });
}
@end
int main(int argc,const char **argv) {
    @autoreleasepool {
        NSApplication *app=NSApplication.sharedApplication;
        __attribute__((objc_precise_lifetime)) TouchLink *delegate=[TouchLink new];
        app.delegate=delegate;
        [app run];
        (void)delegate;
    }
    return 0;
}
