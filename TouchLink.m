// SPDX-License-Identifier: GPL-3.0-only
// macOS display binding for the iDream USB panel. Optional launch at login.
// Only two fixed, bodyless messages to the VM's local share service.
// See meganemura/touchbind for the service matching technique and
// kduma-OSS/SWIFT-Virtual-Touch-Driver for the hand report experiments.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/IOKitLib.h>
#import <ServiceManagement/ServiceManagement.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>
#include <string.h>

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
static NSButton *loginButton;
static dispatch_queue_t senderQueue;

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

// The built-in iPac Touch Pointer identifies the intended guest even while
// the optional touch panel is disconnected. No account or VM IDs are read.
static BOOL hasGuestPointer(void) {
    const char *classes[]={"IOUSBHostDevice","IOHIDDevice","AppleUserHIDEventService"};
    for (int i=0; i<3; i++) {
        io_iterator_t it=0;
        if (IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceMatching(classes[i]),&it)!=KERN_SUCCESS) continue;
        io_service_t service;
        BOOL foundDevice=NO;
        while ((service=IOIteratorNext(it))) {
            int vid=number(service,i ? CFSTR("VendorID") : CFSTR("idVendor"));
            int pid=number(service,i ? CFSTR("ProductID") : CFSTR("idProduct"));
            IOObjectRelease(service);
            if (vid==0x1209 && (pid==1 || pid==0x2770)) { foundDevice=YES; break; }
        }
        IOObjectRelease(it);
        if (foundDevice) return YES;
    }
    return NO;
}

// iDream routes 10.0.2.4:80 to its in-process virtual share via a Unix socket.
// No DNS, proxy, redirects, cookies, payloads or persistent connection.
static BOOL sendStatus(BOOL mapped) {
    if (!hasGuestPointer()) return NO;
    int fd=socket(AF_INET,SOCK_STREAM,0);
    if(fd<0) return NO;
    struct timeval limit={.tv_sec=2};
    int on=1;
    setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&on,sizeof on);
    setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&limit,sizeof limit);
    setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&limit,sizeof limit);
    struct sockaddr_in addr={.sin_len=sizeof(addr),.sin_family=AF_INET,.sin_port=htons(80)};
    inet_pton(AF_INET,"10.0.2.4",&addr.sin_addr);
    const char *request=mapped
        ? "PUT /.idream/touch/mapped HTTP/1.1\r\nHost: 10.0.2.4\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        : "PUT /.idream/touch/ready HTTP/1.1\r\nHost: 10.0.2.4\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
    char response[12];
    BOOL ok=connect(fd,(struct sockaddr *)&addr,sizeof addr)==0 &&
        send(fd,request,strlen(request),0)==(ssize_t)strlen(request) &&
        recv(fd,response,sizeof response,MSG_WAITALL)==(ssize_t)sizeof response &&
        !memcmp(response,"HTTP/1.",7) && !memcmp(response+8," 204",4);
    close(fd);
    return ok;
}
static void signalHost(BOOL mapped, int remaining) {
    dispatch_async(senderQueue,^{
        if (!sendStatus(mapped) && remaining>0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC),queue,^{
                if (mapped == (panel!=0)) signalHost(mapped,remaining-1);
            });
        }
    });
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
         @"iDream 274 connects the panel after login. If it stays disconnected, select the drawing hand in the iDream toolbar.",NO);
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
                CFUUIDRef uuid=CGDisplayCreateUUIDFromDisplayID(CGMainDisplayID());
                if(uuid) {
                    displayID=CFBridgingRelease(CFUUIDCreateString(NULL,uuid));
                    CFRelease(uuid);
                }
                if (!displayID.length) {
                    show(@"No display found",@"Reopen Touch Link after the Mac desktop appears.",NO);
                } else {
                    kern_return_t result=IORegistryEntrySetCFProperty(service,CFSTR("displayUUID"),(__bridge CFStringRef)displayID);
                    if (result == KERN_SUCCESS) {
                        signalHost(YES,8);
                        show(@"Display mapping written",@"No test is required. To check native touch, tap below with two fingers. If needed, select the middle hand for two seconds and then the drawing hand.",YES);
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
- (void)loginChanged:(NSButton *)sender {
    SMAppService *service=SMAppService.mainAppService;
    NSError *error=nil;
    BOOL enable=sender.state==NSControlStateValueOn;
    BOOL ok=enable ? [service registerAndReturnError:&error] : [service unregisterAndReturnError:&error];
    sender.state=service.status==SMAppServiceStatusEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    if (!ok || (enable && service.status!=SMAppServiceStatusEnabled)) {
        NSAlert *alert=[NSAlert new];
        alert.messageText=@"Check Login Items in System Settings";
        alert.informativeText=@"Keep Touch Link in Applications. In General → Login Items & Extensions, add or remove Touch Link under Open at Login. The app can still be opened manually.";
        [alert addButtonWithTitle:@"Open Settings"];
        [alert addButtonWithTitle:@"Later"];
        [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
            if (response==NSAlertFirstButtonReturn) [SMAppService openSystemSettingsLoginItems];
        }];
    }
}
- (void)open:(id)sender {
    loginButton.state=SMAppService.mainAppService.status==SMAppServiceStatusEnabled ? NSControlStateValueOn : NSControlStateValueOff;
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
    // Exclude clicks and trackpad presses even when a mouse is attached.
    g.buttonMask=0;
    g.numberOfTouchesRequired=2;
    g.allowedTouchTypes=NSTouchTypeMaskDirect;
    [pad addGestureRecognizer:g];
    loginButton=[NSButton checkboxWithTitle:@"Open quietly at login" target:self action:@selector(loginChanged:)];
    loginButton.frame=NSMakeRect(24,20,230,26);
    [window.contentView addSubview:loginButton];
    item=[NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    item.button.title=@"Touch";
    NSMenu *menu=[NSMenu new];
    NSMenuItem *open=[menu addItemWithTitle:@"Show Touch Link" action:@selector(open:) keyEquivalent:@""];
    open.target=self;
    [menu addItemWithTitle:@"Quit Touch Link" action:@selector(terminate:) keyEquivalent:@"q"];
    item.menu=menu;
    if (![NSUserDefaults.standardUserDefaults boolForKey:@"didShowTouchSetup274"]) {
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"didShowTouchSetup274"];
        [self open:nil];
    }
    senderQueue=dispatch_queue_create("TouchLink.status",DISPATCH_QUEUE_SERIAL);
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
        if(r==KERN_SUCCESS) {
            matched(NULL,found);
            if (!panel) signalHost(NO,12);
        }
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
