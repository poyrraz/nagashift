#!/bin/bash
# NagaShift - Razer Naga V2 HyperSpeed side buttons + Shift/Ctrl/Option/Cmd on macOS
#
#   Install:    bash nagashift.sh
#   Uninstall:  bash nagashift.sh uninstall   (or the button in the app's window)
#   Package:    bash nagashift.sh package     (makes dist/NagaShift.dmg to share)
#
# What it does: sends the Naga's side buttons as real mouse buttons instead of
# number keys, so keyboard modifiers work with them. Bluetooth and 2.4 GHz.
#   Side 1-12 -> BUTTON6 - BUTTON17
# It never starts by itself: you open it, and turn it on or off in
# the menu bar, the Dock menu or its window.
# What it does not do: no network access, no key logging, no admin (sudo) password.
# From other keyboards it only learns whether Shift/Ctrl/Option/Cmd is held.
#
# MIT License, Copyright (c) 2026 poyrraz. Full text in the LICENSE file.
set -euo pipefail
# Run only macOS's own tools; keep installed files private to this user.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077

VERSION="1.0.0"
ID="local.nagashift"
APP="$HOME/Applications/NagaShift.app"            # where this script installs it
DMG_APP="/Applications/NagaShift.app"              # where people drag it from the disk image
AGENT="$HOME/Library/LaunchAgents/$ID.plist"   # only used by early test builds
PREFS="$HOME/Library/Preferences/$ID.plist"      # macOS may keep the icon position here
NAGA_USB='{"VendorID":5426,"ProductID":180}'
NAGA_BT='{"VendorID":1678,"ProductID":181}'

[ "$(uname)" = "Darwin" ] || { echo "This script is for macOS only."; exit 1; }
[ "$(id -u)" != "0" ] || { echo "Do not run this with sudo; run it as your normal user."; exit 1; }

ours() { # is there a NagaShift at this path?
  [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null)" = "$ID" ]
}

cleanup() {
  launchctl bootout "gui/$(id -u)/$ID" 2>/dev/null || true
  pkill -TERM -U "$(id -u)" -x NagaShift 2>/dev/null || true
  for _ in 1 2 3 4 5; do pgrep -U "$(id -u)" -x NagaShift >/dev/null || break; sleep 1; done
  for n in "$NAGA_USB" "$NAGA_BT"; do
    /usr/bin/hidutil property --matching "$n" --set '{"UserKeyMapping":[]}' >/dev/null 2>&1 || true
  done
  # Reset permissions while the app still exists: macOS looks it up by its ID.
  PERMISSIONS_LEFT=""
  if ours "$APP" || ours "$DMG_APP"; then
    for service in ListenEvent Accessibility; do
      tccutil reset "$service" "$ID" >/dev/null 2>&1 || PERMISSIONS_LEFT=1
    done
    tccutil reset PostEvent "$ID" >/dev/null 2>&1 || true
  fi
  rm -f "$AGENT"
  rm -rf "$APP"
  if ours "$DMG_APP"; then rm -rf "$DMG_APP" || true; fi
  defaults delete "$ID" >/dev/null 2>&1 || true
  rm -f "$PREFS"
}

if [ "${1:-}" = "uninstall" ]; then
  cleanup
  LEFT=""
  for f in "$APP" "$AGENT" "$PREFS"; do
    if [ -e "$f" ]; then echo "Still there: $f"; LEFT=1; fi
  done
  if ours "$DMG_APP"; then echo "Still there: $DMG_APP (drag it to the Trash)"; LEFT=1; fi
  if pgrep -U "$(id -u)" -x NagaShift >/dev/null; then echo "Still running: NagaShift"; LEFT=1; fi
  if [ -n "$LEFT" ]; then echo "NagaShift was not fully removed."; exit 1; fi
  echo "Checked: app, startup file, settings file and running process are all gone."
  if [ -n "$PERMISSIONS_LEFT" ]; then
    echo "macOS did not reset the permissions. Remove NagaShift with the - button in"
    echo "Privacy & Security > Input Monitoring and Accessibility."
  fi
  exit 0
fi

case "${1:-}" in ""|package) ;; *) echo "Unknown option: $1. Use no option, uninstall or package."; exit 1;; esac

if ! xcode-select -p >/dev/null 2>&1; then
  xcode-select --install || true
  echo "Apple's compiler is required. Click Install in the window that opens,"
  echo "then run this command again."
  exit 1
fi

case "$HOME" in *[\<\>\&]*) echo "Your home folder path contains an unsupported character."; exit 1;; esac

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/nagashift.m" <<'SOURCE'
// NagaShift - turned on and off from the menu bar, the Dock or its window.
#import <Cocoa/Cocoa.h>
#include <IOKit/hid/IOHIDManager.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>

// The two ways a Naga V2 HyperSpeed shows up on a Mac. This table is the only
// place that says which devices the app may listen to or change.
typedef struct { int vendor, product; bool keyboard_part_only; } naga;
static const naga nagas[] = {
    {0x1532, 0x00b4, true},  // 2.4 GHz receiver: has a separate keyboard part
    {0x068e, 0x00b5, false}, // Bluetooth: keyboard and mouse in one
};
#define NAGAS (sizeof nagas / sizeof *nagas)

// The keys that side buttons 1 to 12 type from the factory: 1 to 9, 0, - and =.
static const uint8_t side_keys[] = {0x1e, 0x1f, 0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x2d, 0x2e};
#define SIDES ((int)sizeof side_keys)
#define FIRST_BUTTON 6 // side button 1 becomes mouse button 6

static IOHIDManagerRef manager; // NULL = not listening to the Naga
static int devices = 0;
static uint16_t down_now = 0;   // one bit for each side button that is held
static void (^changed)(void);   // updates the menu and window

// ---- Sending mouse buttons -------------------------------------------------

static void send_button(int side, bool down) {
    const CGEventFlags wanted = kCGEventFlagMaskShift | kCGEventFlagMaskControl
                              | kCGEventFlagMaskAlternate | kCGEventFlagMaskCommand;
    CGEventRef here = CGEventCreate(NULL);
    CGPoint pointer = here ? CGEventGetLocation(here) : CGPointZero;
    CGMouseButton number = (CGMouseButton)(FIRST_BUTTON + side - 1); // macOS counts from 0
    CGEventRef click = here ? CGEventCreateMouseEvent(NULL, down ? kCGEventOtherMouseDown : kCGEventOtherMouseUp,
                                                      pointer, number) : NULL;
    if (click) {
        CGEventSetIntegerValueField(click, kCGMouseEventButtonNumber, number);
        CGEventSetFlags(click, CGEventSourceFlagsState(kCGEventSourceStateHIDSystemState) & wanted);
        CGEventPost(kCGHIDEventTap, click);
        CFRelease(click);
    }
    if (here) CFRelease(here);
}

// Records and sends a change; repeated reports of the same state do nothing.
static void set_side(int side, bool down) {
    uint16_t bit = (uint16_t)(1u << side);
    if (((down_now & bit) != 0) == down) return;
    down_now ^= bit;
    send_button(side, down);
}

static void let_go(void) { for (int side = 0; side < SIDES; side++) set_side(side, false); }

// ---- Silencing the number keys ---------------------------------------------

// Runs one of macOS's own tools and returns its exit code.
static int run_tool(char *const arg[], char *const env[]) {
    int status = -1;
    pid_t child;
    posix_spawn_file_actions_t quiet;
    posix_spawn_file_actions_init(&quiet);
    posix_spawn_file_actions_addopen(&quiet, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    if (posix_spawn(&child, arg[0], &quiet, NULL, arg, env) == 0) waitpid(child, &status, 0);
    posix_spawn_file_actions_destroy(&quiet);
    return status;
}

// The side buttons would otherwise type a number as well. macOS's hidutil can
// swap keys on one device: each number becomes a key that macOS ignores.
static void silence_numbers(bool silent) {
    const unsigned long long keyboard = 0x700000000, ignored = keyboard | 0xa4;
    char swaps[1600] = "";
    size_t used = 0;
    for (int side = 0; silent && side < SIDES; side++)
        used += (size_t)snprintf(swaps + used, sizeof swaps - used,
            "%s{\"HIDKeyboardModifierMappingSrc\":%llu,\"HIDKeyboardModifierMappingDst\":%llu}",
            side ? "," : "", keyboard | side_keys[side], ignored);
    char change[1700];
    snprintf(change, sizeof change, "{\"UserKeyMapping\":[%s]}", swaps);
    for (size_t i = 0; i < NAGAS; i++) {
        char device[128];
        snprintf(device, sizeof device, "{\"VendorID\":%d,\"ProductID\":%d%s}", nagas[i].vendor, nagas[i].product,
                 nagas[i].keyboard_part_only ? ",\"PrimaryUsagePage\":1,\"PrimaryUsage\":6" : "");
        char *arg[] = {"/usr/bin/hidutil", "property", "--matching", device, "--set", change, NULL};
        char *env[] = {NULL};
        run_tool(arg, env);
    }
}

// ---- Listening to the Naga -------------------------------------------------

static void on_value(void *c, IOReturn r, void *s, IOHIDValueRef v) {
    (void)c; (void)r; (void)s;
    IOHIDElementRef key = IOHIDValueGetElement(v);
    if (IOHIDElementGetUsagePage(key) != 0x07) return; // 7 = keyboard keys
    for (int side = 0; side < SIDES; side++)
        if (IOHIDElementGetUsage(key) == side_keys[side]) set_side(side, IOHIDValueGetIntegerValue(v) != 0);
}

static void on_connect(void *c, IOReturn r, void *s, IOHIDDeviceRef d) {
    (void)c; (void)r; (void)s; (void)d;
    devices++;
    silence_numbers(true);
    if (changed) changed();
    // macOS may set the device up late when it wakes over Bluetooth; silence once more.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (manager && devices > 0) silence_numbers(true);
    });
}

static void on_disconnect(void *c, IOReturn r, void *s, IOHIDDeviceRef d) {
    (void)c; (void)r; (void)s; (void)d;
    if (devices > 0) devices--;
    let_go();
    if (changed) changed();
}

static bool has_permissions(void) { return CGPreflightListenEventAccess() && CGPreflightPostEventAccess(); }

static bool start_listening(void) {
    if (manager) return true;
    if (!has_permissions()) return false;
    NSMutableArray *match = [NSMutableArray array];
    for (size_t i = 0; i < NAGAS; i++) {
        NSMutableDictionary *device = [@{@"VendorID": @(nagas[i].vendor), @"ProductID": @(nagas[i].product)} mutableCopy];
        if (nagas[i].keyboard_part_only) [device addEntriesFromDictionary:@{@"PrimaryUsagePage": @1, @"PrimaryUsage": @6}];
        [match addObject:device];
    }
    IOHIDManagerRef m = IOHIDManagerCreate(NULL, kIOHIDOptionsTypeNone);
    if (!m) return false;
    IOHIDManagerSetDeviceMatchingMultiple(m, (__bridge CFArrayRef)match);
    // Ask the device for keyboard keys only; mouse movement is not delivered.
    IOHIDManagerSetInputValueMatching(m, (__bridge CFDictionaryRef)@{@"UsagePage": @0x07});
    IOHIDManagerRegisterDeviceMatchingCallback(m, on_connect, NULL);
    IOHIDManagerRegisterDeviceRemovalCallback(m, on_disconnect, NULL);
    IOHIDManagerRegisterInputValueCallback(m, on_value, NULL);
    IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    if (IOHIDManagerOpen(m, kIOHIDOptionsTypeNone) != kIOReturnSuccess) {
        IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetMain(), kCFRunLoopCommonModes);
        CFRelease(m);
        devices = 0;
        return false;
    }
    manager = m;
    return true;
}

// Lets go of the Naga: closes the device and gives the number keys back.
static void stop_listening(void) {
    if (manager) {
        IOHIDManagerRef m = manager;
        manager = NULL;
        IOHIDManagerRegisterInputValueCallback(m, NULL, NULL);
        IOHIDManagerRegisterDeviceMatchingCallback(m, NULL, NULL);
        IOHIDManagerRegisterDeviceRemovalCallback(m, NULL, NULL);
        IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetMain(), kCFRunLoopCommonModes);
        IOHIDManagerClose(m, kIOHIDOptionsTypeNone);
        CFRelease(m);
    }
    devices = 0;
    let_go();
    silence_numbers(false);
}

// ---- Menu bar icon ---------------------------------------------------------

// A one-colour mouse with side keys: solid when on, outlined when off. macOS
// recolours it for light and dark menu bars.
static NSImage *menu_bar_icon(BOOL on) {
    NSImage *image = [NSImage imageWithSize:NSMakeSize(18, 18) flipped:NO drawingHandler:^BOOL(NSRect rect) {
        (void)rect;
        NSBezierPath *details = [NSBezierPath bezierPath];
        for (int row = 0; row < 3; row++)
            for (int column = 0; column < 2; column++)
                [details appendBezierPathWithRect:NSMakeRect(5 + column * 2.5, 5 + row * 2.5, 1.5, 1.5)];
        [details appendBezierPathWithRoundedRect:NSMakeRect(10.75, 10.5, 1.5, 4) xRadius:.75 yRadius:.75];
        [NSColor.blackColor set];
        if (on) {
            NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(3, 1, 12, 16) xRadius:5.5 yRadius:5.5];
            [body appendBezierPath:details];
            body.windingRule = NSWindingRuleEvenOdd;
            [body fill];
        } else {
            NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(3.6, 1.6, 10.8, 14.8) xRadius:4.9 yRadius:4.9];
            body.lineWidth = 1.2;
            [body stroke];
            [details fill];
        }
        return YES;
    }];
    image.template = YES;
    image.accessibilityDescription = on ? @"NagaShift, on" : @"NagaShift, off";
    return image;
}

// ---- World of Warcraft command ---------------------------------------------

#define ROWS 5 // side button alone, and with Shift, Ctrl, Option, Cmd

// Writes the chat command that binds the side buttons. bars[] holds the action
// bar (1-8) for each row, 0 = leave as is. WoW accepts at most 255 characters.
static bool wow_command(const int bars[ROWS], char *out, size_t size) {
    static const char *prefix[ROWS] = {"", "SHIFT-", "CTRL-", "ALT-", "META-"};
    bool any = false;
    snprintf(out, size, "/run local function b(p,n)for i=1,12 do SetBinding(p..\"BUTTON\"..i+5,"
                        "(n>0 and\"MULTIACTIONBAR\"..n or\"ACTION\")..\"BUTTON\"..i)end end ");
    for (int i = 0; i < ROWS; i++) {
        if (bars[i] < 1 || bars[i] > 8) continue;
        char part[32];
        snprintf(part, sizeof part, "b(\"%s\",%d)", prefix[i], bars[i] - 1); // bar 2 is MULTIACTIONBAR1
        strlcat(out, part, size);
        any = true;
    }
    strlcat(out, "SaveBindings(GetCurrentBindingSet())", size);
    return any;
}

// ---- App: menu bar, Dock and settings window -------------------------------

@interface AppController : NSObject <NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate>
@end

@implementation AppController {
    NSStatusItem *_item;
    NSMenuItem *_status, *_on, *_off;
    NSWindow *_window;
    NSTextField *_windowStatus, *_input, *_accessibility;
    NSSegmentedControl *_switch;
    NSPopUpButton *_bars[ROWS];
    NSButton *_copy;
    NSTextField *_copied, *_reopen;
    NSTimer *_retry;
    id<NSObject> _activity;
    dispatch_source_t _signal;
    BOOL _wantOn;
}

- (NSMenuItem *)add:(NSString *)title to:(NSMenu *)menu action:(SEL)action key:(NSString *)key {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:key];
    item.target = self;
    return item;
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    (void)n;
    [NSApp disableRelaunchOnLogin]; // do not let macOS reopen it at login

    // Permissions belong to a place on disk, so do not ask for them from a disk
    // image or from the temporary copy macOS makes of a downloaded app.
    NSString *place = NSBundle.mainBundle.bundlePath;
    if ([place hasPrefix:@"/Volumes/"] || [place containsString:@"/AppTranslocation/"]) {
        [self say:@"Move NagaShift to Applications first"
             more:@"Drag NagaShift into the Applications folder and open it there. "
                   "macOS ties its permissions to that place, so it cannot work from here."];
        exit(0);
    }

    // Menu shown next to the Apple menu while the window is in front.
    NSMenu *bar = [NSMenu new], *app = [NSMenu new], *window = [[NSMenu alloc] initWithTitle:@"Window"];
    [self add:@"About NagaShift" to:app action:@selector(showAbout) key:@""];
    [app addItem:NSMenuItem.separatorItem];
    [self add:@"Settings…" to:app action:@selector(showSettings) key:@","];
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"Hide NagaShift" action:@selector(hide:) keyEquivalent:@"h"];
    [app addItemWithTitle:@"Quit NagaShift" action:@selector(terminate:) keyEquivalent:@"q"];
    [window addItemWithTitle:@"Close" action:@selector(performClose:) keyEquivalent:@"w"];
    [bar addItemWithTitle:@"" action:nil keyEquivalent:@""].submenu = app;
    [bar addItemWithTitle:@"Window" action:nil keyEquivalent:@""].submenu = window;
    NSApp.mainMenu = bar;

    // Menu bar icon.
    NSMenu *menu = [NSMenu new];
    menu.delegate = self;
    _status = [menu addItemWithTitle:@"" action:nil keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    _on = [self add:@"On" to:menu action:@selector(turnOn) key:@""];
    _off = [self add:@"Off" to:menu action:@selector(turnOff) key:@""];
    [menu addItem:NSMenuItem.separatorItem];
    [self add:@"Settings…" to:menu action:@selector(showSettings) key:@""];
    [self add:@"About NagaShift" to:menu action:@selector(showAbout) key:@""];
    [menu addItemWithTitle:@"Quit NagaShift" action:@selector(terminate:) keyEquivalent:@""].target = NSApp;
    _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    _item.menu = menu;

    [self buildWindow];
    __weak AppController *weakSelf = self;
    changed = ^{ [weakSelf refresh]; };

    signal(SIGTERM, SIG_IGN);
    _signal = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_signal, ^{ [NSApp terminate:nil]; });
    dispatch_resume(_signal);

    silence_numbers(false); // in case an earlier run ended without cleaning up
    BOOL ready = has_permissions();
    if (!ready) { CGRequestListenEventAccess(); CGRequestPostEventAccess(); }
    [self turnOn];
    if (!ready) { // opened without permissions: the next step stands out until the app is reopened
        _reopen.textColor = NSColor.systemRedColor;
        _reopen.font = [NSFont boldSystemFontOfSize:NSFont.smallSystemFontSize];
        [_window setContentSize:_window.contentView.fittingSize];
        [self showSettings];
    }
}

- (void)say:(NSString *)title more:(NSString *)text {
    NSAlert *alert = [NSAlert new];
    alert.messageText = title;
    alert.informativeText = text;
    [NSApp activateIgnoringOtherApps:YES];
    [alert runModal];
}

- (NSTextField *)small:(NSString *)text {
    NSTextField *label = [NSTextField wrappingLabelWithString:text];
    label.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    label.textColor = NSColor.secondaryLabelColor;
    label.preferredMaxLayoutWidth = 360;
    return label;
}

- (void)buildWindow {
    NSImageView *icon = [NSImageView imageViewWithImage:NSApp.applicationIconImage];
    [icon.widthAnchor constraintEqualToConstant:64].active = YES;
    [icon.heightAnchor constraintEqualToConstant:64].active = YES;
    _windowStatus = [NSTextField labelWithString:@""];
    _windowStatus.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];
    _switch = [NSSegmentedControl segmentedControlWithLabels:@[@"On", @"Off"]
        trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(switched)];
    NSStackView *state = [NSStackView stackViewWithViews:@[_windowStatus, _switch]];
    state.orientation = NSUserInterfaceLayoutOrientationVertical;
    state.alignment = NSLayoutAttributeLeading;
    NSStackView *top = [NSStackView stackViewWithViews:@[icon, state]];
    top.spacing = 14;

    _input = [NSTextField labelWithString:@""];
    _accessibility = [NSTextField labelWithString:@""];
    NSGridView *grid = [NSGridView gridViewWithViews:@[
        @[[NSTextField labelWithString:@"Input Monitoring"], _input,
          [NSButton buttonWithTitle:@"Open…" target:self action:@selector(openInputMonitoring)]],
        @[[NSTextField labelWithString:@"Accessibility"], _accessibility,
          [NSButton buttonWithTitle:@"Open…" target:self action:@selector(openAccessibility)]]]];
    grid.rowAlignment = NSGridRowAlignmentFirstBaseline;
    grid.columnSpacing = 20;

    // World of Warcraft: pick a bar for each key, then copy the command.
    NSArray<NSString *> *names = @[@"Side buttons", @"Shift + side buttons", @"Ctrl + side buttons",
                                   @"Option + side buttons", @"Cmd + side buttons"];
    NSMutableArray *rows = [NSMutableArray array];
    for (int i = 0; i < ROWS; i++) {
        _bars[i] = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        [_bars[i] addItemWithTitle:@"Leave as is"];
        for (int bar = 1; bar <= 8; bar++) [_bars[i] addItemWithTitle:[NSString stringWithFormat:@"Action Bar %d", bar]];
        [_bars[i] selectItemAtIndex:i < 2 ? i + 1 : 0];
        _bars[i].target = self;
        _bars[i].action = @selector(barsChanged);
        [rows addObject:@[[NSTextField labelWithString:names[(NSUInteger)i]], _bars[i]]];
    }
    NSGridView *bars = [NSGridView gridViewWithViews:rows];
    bars.rowAlignment = NSGridRowAlignmentFirstBaseline;
    bars.columnSpacing = 20;
    NSTextField *title = [NSTextField labelWithString:@"World of Warcraft"];
    title.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];
    _copy = [NSButton buttonWithTitle:@"Copy Command" target:self action:@selector(copyCommand)];
    _copied = [NSTextField labelWithString:@""];
    _copied.textColor = NSColor.secondaryLabelColor;
    NSBox *line = [NSBox new], *line2 = [NSBox new];
    line.boxType = line2.boxType = NSBoxSeparator;

    // Bottom row: uninstall on the left, a small About on the right.
    NSButton *about = [NSButton buttonWithTitle:@"About" target:self action:@selector(showAbout)];
    about.bordered = NO;
    about.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    about.contentTintColor = NSColor.secondaryLabelColor;
    NSStackView *bottom = [NSStackView new];
    [bottom addView:[NSButton buttonWithTitle:@"Uninstall NagaShift…" target:self action:@selector(uninstall)]
          inGravity:NSStackViewGravityLeading];
    [bottom addView:about inGravity:NSStackViewGravityTrailing];

    _reopen = [self small:@"After you allow both for the first time, quit NagaShift and open it once more."];
    NSStackView *all = [NSStackView stackViewWithViews:@[top, grid,
        [self small:@"Input Monitoring lets NagaShift see which side button of the Naga you press.\n"
                     "Accessibility lets it send a mouse button in place of that press."],
        _reopen,
        [self small:@"Quit NagaShift before you change these permissions later. The state shown here can be out of date until you reopen it."],
        line, title, bars, [NSStackView stackViewWithViews:@[_copy, _copied]],
        [self small:@"Paste the command into WoW chat while out of combat. WoW saves it, so you only do this once. "
                     "It replaces what those keys did before."],
        line2, bottom]];
    [bottom.widthAnchor constraintEqualToConstant:360].active = YES;
    [line2.widthAnchor constraintEqualToConstant:360].active = YES;
    [line.widthAnchor constraintEqualToConstant:360].active = YES;
    all.orientation = NSUserInterfaceLayoutOrientationVertical;
    all.alignment = NSLayoutAttributeLeading;
    all.spacing = 16;
    [all setCustomSpacing:10 afterView:title];
    all.edgeInsets = NSEdgeInsetsMake(20, 24, 20, 24);

    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 408, 260)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:YES];
    _window.title = @"NagaShift";
    _window.releasedWhenClosed = NO;
    _window.restorable = NO;
    _window.delegate = self;
    _window.contentView = all;
    [_window setContentSize:all.fittingSize];
    [_window center];
}

- (void)showSettings {
    [self refresh];
    [NSApp activateIgnoringOtherApps:YES];
    [_window makeKeyAndOrderFront:nil];
}

// The standard macOS About panel. The link opens in the browser, only when clicked.
- (void)showAbout {
    NSMutableParagraphStyle *centered = [NSMutableParagraphStyle new];
    centered.alignment = NSTextAlignmentCenter;
    centered.paragraphSpacing = 6;
    NSDictionary *style = @{NSFontAttributeName: [NSFont systemFontOfSize:NSFont.smallSystemFontSize],
                            NSForegroundColorAttributeName: NSColor.labelColor,
                            NSParagraphStyleAttributeName: centered};
    NSString *link = @"github.com/poyrraz";
    NSString *text = [NSString stringWithFormat:@"Razer Naga side buttons with Shift, Ctrl, Option and Cmd.\n"
        "Made by poyrraz\n%@\n"
        "Not affiliated with Razer or Blizzard.", link];
    NSMutableAttributedString *credits = [[NSMutableAttributedString alloc] initWithString:text attributes:style];
    [credits addAttribute:NSLinkAttributeName value:[NSURL URLWithString:@"https://github.com/poyrraz"]
                    range:[text rangeOfString:link]];
    [NSApp activateIgnoringOtherApps:YES];
    [NSApp orderFrontStandardAboutPanelWithOptions:@{NSAboutPanelOptionCredits: credits}];
}

- (void)barsChanged {
    int chosen = 0;
    for (int i = 0; i < ROWS; i++) chosen += _bars[i].indexOfSelectedItem > 0;
    _copy.enabled = chosen > 0;
    _copied.stringValue = @"";
}

// Only writes to the clipboard, and only when clicked. It never reads it.
- (void)copyCommand {
    int bars[ROWS];
    char command[512];
    for (int i = 0; i < ROWS; i++) bars[i] = (int)_bars[i].indexOfSelectedItem;
    if (!wow_command(bars, command, sizeof command)) return;
    [NSPasteboard.generalPasteboard clearContents];
    BOOL ok = [NSPasteboard.generalPasteboard setString:@(command) forType:NSPasteboardTypeString];
    _copied.stringValue = ok ? @"Copied" : @"Could not copy";
}

// Undoes everything the app has set on this Mac, after asking.
- (void)uninstall {
    NSAlert *ask = [NSAlert new];
    ask.messageText = @"Uninstall NagaShift?";
    ask.informativeText = @"This removes its permissions and settings file and moves the app to the Trash. "
                           "The side buttons type 1 to = again. Your WoW key bindings stay.";
    [ask addButtonWithTitle:@"Uninstall"];
    [ask addButtonWithTitle:@"Cancel"];
    if ([ask runModal] != NSAlertFirstButtonReturn) return;

    [self turnOff];
    NSString *name = NSBundle.mainBundle.bundleIdentifier;
    if (!name) return;
    extern char **environ;
    char *listen[] = {"/usr/bin/tccutil", "reset", "ListenEvent", (char *)name.UTF8String, NULL};
    char *access[] = {"/usr/bin/tccutil", "reset", "Accessibility", (char *)name.UTF8String, NULL};
    char *post[] = {"/usr/bin/tccutil", "reset", "PostEvent", (char *)name.UTF8String, NULL};
    BOOL permissions = run_tool(listen, environ) == 0;
    permissions = run_tool(access, environ) == 0 && permissions;
    run_tool(post, environ);

    [NSStatusBar.systemStatusBar removeStatusItem:_item];
    [NSUserDefaults.standardUserDefaults removePersistentDomainForName:name];
    NSString *settings = [NSHomeDirectory() stringByAppendingFormat:@"/Library/Preferences/%@.plist", name];
    [NSFileManager.defaultManager removeItemAtPath:settings error:nil];

    NSURL *app = NSBundle.mainBundle.bundleURL;
    BOOL moved = [NSFileManager.defaultManager trashItemAtURL:app resultingItemURL:nil error:nil];
    if (!moved) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[app]];
    NSString *more = moved ? @"The app is in the Trash." : @"macOS did not let the app move itself. Drag NagaShift to the Trash in the Finder window.";
    if (!permissions) more = [more stringByAppendingString:@"\n\nThe permissions could not be removed. In Privacy & Security, "
        "select NagaShift under Input Monitoring and Accessibility and click the - button."];
    [self say:moved && permissions ? @"NagaShift is uninstalled" : @"Almost done" more:more];
    exit(0); // skips the normal quit, which could write the settings file again
}

- (void)switched { if (_switch.selectedSegment == 0) [self turnOn]; else [self turnOff]; }

- (void)windowDidBecomeKey:(NSNotification *)n { (void)n; [self refresh]; }

// Clicking the Dock icon opens the window; closing the window keeps the app on.
- (BOOL)applicationShouldHandleReopen:(NSApplication *)a hasVisibleWindows:(BOOL)v { (void)a; (void)v; [self showSettings]; return NO; }
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)a { (void)a; return NO; }

// Right-clicking the Dock icon.
- (NSMenu *)applicationDockMenu:(NSApplication *)a {
    (void)a;
    NSMenu *menu = [NSMenu new];
    [self add:@"On" to:menu action:@selector(turnOn) key:@""].state = _on.state;
    [self add:@"Off" to:menu action:@selector(turnOff) key:@""].state = _off.state;
    return menu;
}

- (void)turnOn {
    _wantOn = YES;
    if (start_listening()) {
        [_retry invalidate]; _retry = nil;
        // Keep macOS from napping the app and delaying presses (the Mac can still sleep).
        if (!_activity)
            _activity = [NSProcessInfo.processInfo
                beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep | NSActivityLatencyCritical
                                  reason:@"Naga buttons"];
    } else if (!_retry) {
        _retry = [NSTimer scheduledTimerWithTimeInterval:3 target:self selector:@selector(turnOn) userInfo:nil repeats:YES];
    }
    [self refresh];
}

- (void)turnOff {
    _wantOn = NO;
    [_retry invalidate]; _retry = nil;
    stop_listening();
    if (_activity) { [NSProcessInfo.processInfo endActivity:_activity]; _activity = nil; }
    [self refresh];
}

// Opens a page of the System Settings app on this Mac; nothing goes online.
static void open_privacy_page(NSString *page) {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:
        [@"x-apple.systempreferences:com.apple.preference.security?" stringByAppendingString:page]]];
}
- (void)openInputMonitoring { open_privacy_page(@"Privacy_ListenEvent"); }
- (void)openAccessibility { open_privacy_page(@"Privacy_Accessibility"); }

- (void)menuWillOpen:(NSMenu *)m { (void)m; [self refresh]; }

- (void)refresh {
    BOOL running = manager != NULL;
    NSString *text = !_wantOn ? @"Off: side buttons type numbers"
        : !has_permissions() ? @"Allow both permissions, then reopen"
        : !running ? @"Quit and reopen NagaShift"
        : devices == 0 ? @"Naga not connected" : @"Naga connected, working";
    _status.title = text;
    _windowStatus.stringValue = text;
    _on.state = _wantOn ? NSControlStateValueOn : NSControlStateValueOff;
    _off.state = _wantOn ? NSControlStateValueOff : NSControlStateValueOn;
    _switch.selectedSegment = _wantOn ? 0 : 1;
    _input.stringValue = CGPreflightListenEventAccess() ? @"✓ Allowed" : @"Not allowed";
    _accessibility.stringValue = CGPreflightPostEventAccess() ? @"✓ Allowed" : @"Not allowed";
    _item.button.image = menu_bar_icon(running);
}

- (void)applicationWillTerminate:(NSNotification *)n { (void)n; [self turnOff]; }
@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        static AppController *u; // the delegate is held weakly
        u = [AppController new];
        app.delegate = u;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        [app run];
    }
    return 0;
}
SOURCE

cat > "$TMP/icon.c" <<'ICON'
// Draws the NagaShift icon with plain math. Runs once, during installation.
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>
typedef struct { float r, g, b; } col;
#define SHAPE (820.f / 1024) // Apple leaves a clear margin around the shape
static float clampf(float x, float a, float b) { return x < a ? a : x > b ? b : x; }
static float smooth(float a, float b, float x) { x = clampf((x - a) / (b - a), 0, 1); return x * x * (3 - 2 * x); }
static col mix(col a, col b, float t) { t = clampf(t, 0, 1); return (col){a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t}; }
static col add(col a, col b, float k) { return (col){a.r + b.r * k, a.g + b.g * k, a.b + b.b * k}; }
static col mul(col a, float k) { return (col){a.r * k, a.g * k, a.b * k}; }
static float hash(int x, int y) { uint32_t h = (uint32_t)x * 374761393u + (uint32_t)y * 668265263u; h = (h ^ (h >> 13)) * 1274126177u; return (float)((h ^ (h >> 16)) & 0xffff) / 65535.f; }
static float noise(float x, float y) {
    int i = (int)floorf(x), j = (int)floorf(y); float u = smooth(0, 1, x - i), v = smooth(0, 1, y - j);
    float a = hash(i, j) * (1 - u) + hash(i + 1, j) * u, b = hash(i, j + 1) * (1 - u) + hash(i + 1, j + 1) * u;
    return a * (1 - v) + b * v;
}
static float paint(float x, float y) { return .55f * noise(x, y) + .3f * noise(x * 2.1f + 7, y * 2.1f) + .15f * noise(x * 4.3f, y * 4.3f + 3); }
static float box(float x, float y, float w, float h, float r) { float a = fabsf(x) - w + r, b = fabsf(y) - h + r; return hypotf(fmaxf(a, 0), fmaxf(b, 0)) + fminf(fmaxf(a, b), 0) - r; }

// Mouse outline in its own coordinates (nose up). Negative inside.
static float body(float x, float y) {
    float w = .40f + .05f * cosf(y * 3.0f + .9f);
    if (x < 0) w += .10f * expf(-(y + .12f) * (y + .12f) * 9);   // thumb side bulge
    float e = powf(powf(fabsf(x) / w, 2.5f) + powf(fabsf(y) / .70f, 2.7f), 1 / 2.6f);
    return (e - 1) * .42f;
}
#define COLS 3
#define ROWS 4
// Side keypad laid out on the curved flank: s runs around the shell from its left edge, y along it.
static float flank(float x, float y) {
    float w = .40f + .05f * cosf(y * 3.0f + .9f) + .10f * expf(-(y + .12f) * (y + .12f) * 9);
    float edge = -w * powf(clampf(1 - powf(fabsf(y) / .70f, 2.7f), 0, 1), 1 / 2.5f);
    return acosf(clampf(1 - (x - edge) / .46f, -1, 1));
}
static float side(float x, float y, int *id, float *cx, float *cy) {
    float s = flank(x, y), best = 9;
    for (int r = 0; r < ROWS; r++) for (int c = 0; c < COLS; c++) {
        float ps = s - (.56f + c * .315f), py = y - (.185f - r * .142f) + .10f * (s - .87f);
        float d = box(ps * .36f, py, .049f, .060f, .020f);
        if (d < best) { best = d; *id = r * COLS + c; *cx = ps * .36f / .049f; *cy = py / .060f; }
    }
    return best;
}
static float recess(float x, float y) { // the pocket the keys sit in; follows the shell
    float s = flank(x, y);
    return box((s - .87f) * .36f, y + .028f + .10f * (s - .87f), .180f, .300f, .075f);
}
static float height(float x, float y) {
    float d = -body(x, y); if (d <= 0) return 0;
    float h = .34f * sqrtf(clampf(1 - powf(1 - clampf(d / .42f, 0, 1), 2), 0, 1));
    float p = recess(x, y);
    if (y > .08f) h -= .035f * (1 - smooth(.008f, .026f, fabsf(x - .07f)));
    h -= .03f * (1 - smooth(.006f, .024f, fabsf(y - .08f + .25f * (x - .07f) * (x - .07f)))) * smooth(.0f, .04f, p) * smooth(-.2f, -.1f, x);
    int id; float cx, cy;
    h -= .030f * (1 - smooth(-.018f, .010f, p));                       // pocket
    if (p < .02f) h += .040f * (1 - smooth(-.020f, .004f, side(x, y, &id, &cx, &cy)));  // raised keys
    return h;
}
static const col GOLD_HI = {1.f, .90f, .52f}, GOLD = {.86f, .58f, .17f}, GOLD_LO = {.30f, .14f, .04f};

#define CORNER .47f
static float outline(float X, float Y) { return box(X, Y, 1, 1, CORNER); } // macOS app icon shape
static col shade(float X, float Y) {
    const float A = -.38f, ca = cosf(A), sa = sinf(A);
    const float Z = 1.06f;           // zoom
    const float OX = .03f, OY = -.01f;
    float m = 1 + outline(X, Y);
    // background: ember glow with painted rays
    float R = hypotf(X, Y), th = atan2f(Y, X);
    col bg = mix((col){.98f, .55f, .13f}, (col){.23f, .055f, .02f}, smooth(.05f, 1.02f, R + .16f * (paint(X * 3 + 9, Y * 3) - .5f)));
    float ray = powf(.5f + .5f * sinf(th * 9 + 2.5f * paint(th * 2 + 5, R * 2)), 3);
    bg = add(bg, (col){.55f, .27f, .05f}, ray * .55f * smooth(.95f, .3f, R));
    bg = mul(bg, .80f + .42f * paint(X * 7, Y * 7));
    // mouse
    float x = ((X - OX) * ca + (Y - OY) * sa) / Z, y = (-(X - OX) * sa + (Y - OY) * ca) / Z;
    float sx = X - OX - .05f, sy = Y - OY + .09f, shx = (sx * ca + sy * sa), shy = (-sx * sa + sy * ca);
    bg = mul(bg, 1 - .72f * smooth(.10f, -.06f, body(shx / Z, shy / Z)));               // cast shadow
    float d = body(x, y);
    col c = bg;
    c = add(c, (col){1.f, .62f, .18f}, .55f * expf(-fmaxf(d, 0) * 17));         // rim glow
    if (d < 0) {
        const float e = .012f;
        float hx = (height(x + e, y) - height(x - e, y)) / (2 * e), hy = (height(x, y + e) - height(x, y - e)) / (2 * e);
        hx = clampf(hx, -3, 3); hy = clampf(hy, -3, 3);
        float nx = -hx, ny = -hy, nz = 1.0f, l = sqrtf(nx * nx + ny * ny + nz * nz); nx /= l; ny /= l; nz /= l;
        float wx = nx * ca - ny * sa, wy = nx * sa + ny * ca;                   // back to screen
        float dif = clampf(wx * -.48f + wy * .66f + nz * .58f, 0, 1);
        float spec = powf(clampf(wx * -.30f + wy * .44f + nz * .85f, 0, 1), 26);
        float back = powf(clampf(1 - nz, 0, 1), 1.6f) * clampf(.3f + wx * .7f - wy * .6f, 0, 1);
        col steel = mix((col){.045f, .035f, .05f}, (col){.42f, .33f, .30f}, dif * (.72f + .5f * paint(x * 9, y * 5)));
        c = add(steel, (col){1.f, .88f, .66f}, spec * .75f);
        c = add(c, (col){1.f, .45f, .10f}, back * .95f);
        // gold trim around the shell
        float trim = 1 - smooth(.012f, .024f, fabsf(d + .030f));
        c = mix(c, mix(GOLD_LO, GOLD_HI, clampf(dif * 1.25f, 0, 1)), trim * .92f);
        // scroll wheel
        float w = box(x - .07f, y - .36f, .040f, .120f, .038f);
        c = mix(c, (col){.03f, .015f, .01f}, 1 - smooth(.012f, .034f, w));
        if (w < 0) c = mix(GOLD_LO, GOLD_HI, clampf(1 - fabsf(x - .062f) / .042f, 0, 1) * (.45f + .55f * (sinf(y * 95) > -.2f)));
        // side panel with 12 glowing runes
        int id = 0; float cx = 0, cy = 0, s = side(x, y, &id, &cx, &cy), p = recess(x, y);
        c = mix(c, (col){.050f, .022f, .018f}, .80f * (1 - smooth(-.016f, .004f, p)));
        c = mix(c, mix(GOLD_LO, GOLD_HI, clampf(dif * 1.3f, 0, 1)), .80f * (1 - smooth(.006f, .014f, fabsf(p - .006f)))); // inlaid rim
        if (p < .0f) c = add(c, (col){1.f, .40f, .05f}, .40f * expf(-fmaxf(s, 0) * 55));
        if (s < 0) {
            float lit = clampf(.10f + 1.05f * dif + .14f * cy, 0, 1);  // lit by the shell's own light
            col key = mix((col){.30f, .085f, .01f}, (col){1.f, .62f, .15f}, lit);
            key = mix((col){.16f, .04f, .01f}, key, smooth(0, .016f, -s));
            // small invented rune: a stem plus one or two strokes chosen by the button index
            float g = fabsf(cx) + .28f * smooth(.62f, .75f, fabsf(cy)) * 3;
            float k1 = fabsf(cy - (id % 3 - 1) * .35f - cx * ((id & 1) ? .9f : -.9f)) + 3 * smooth(.55f, .7f, fabsf(cx));
            float k2 = fabsf(cy + .3f + cx * ((id & 2) ? .8f : -.8f)) + 3 * smooth(.55f, .7f, fabsf(cx)) + (id % 4 == 0) * 3;
            float rune = fminf(g, fminf(k1, k2));
            c = mix(key, (col){1.f, .97f, .74f}, (1 - smooth(.10f, .30f, rune)) * (.72f + .28f * lit));
        }
        c = mul(c, .93f + .16f * paint(x * 14, y * 14));
    }
    // inner shadow, then bevelled gold frame
    c = mul(c, 1 - .75f * smooth(.70f, .84f, m));
    if (m > .82f) {
        float t = (m - .82f) / .18f;                                            // 0 inner .. 1 outer
        float bev = t < .5f ? t * 2 : (1 - t) * 2;                              // ridge in the middle
        float qx = fmaxf(fabsf(X) - 1 + CORNER, 0), qy = fmaxf(fabsf(Y) - 1 + CORNER, 0), ql = hypotf(qx, qy) + 1e-6f;
        float side_light = .63f + (.305f * (Y > 0 ? qy : -qy) - .16f * (X > 0 ? qx : -qx)) / ql; // lit from the top left
        float l = t < .5f ? 1.18f - side_light : side_light;
        col f = mix(GOLD_LO, GOLD, l + .18f * bev); f = mix(f, GOLD_HI, clampf(l - .62f, 0, 1) * 1.7f);
        f = add(f, GOLD_HI, .55f * (1 - smooth(.0f, .13f, fabsf(t - .5f))));
        f = mul(f, .74f + .5f * paint(X * 13 + 3, Y * 13));
        float notch = fminf(fabsf(X), fabsf(Y));                                // chiselled corners
        if (notch > .47f) f = add(f, GOLD_HI, .25f * smooth(.47f, .53f, notch));
        if (fabsf(notch - .46f) < .014f) f = mul(f, .32f);
        c = mix(f, (col){.06f, .02f, .01f}, smooth(.90f, .99f, t) + 1 - smooth(.0f, .08f, t));
    }
    return c;
}

// ---- Writing the .icns file: a list of PNG images in several sizes ----------

static void put32(unsigned char *p, uint32_t v) { p[0] = v >> 24; p[1] = v >> 16; p[2] = v >> 8; p[3] = v; }

static size_t chunk(unsigned char *out, const char *type, const unsigned char *data, size_t n) {
    put32(out, (uint32_t)n);
    memcpy(out + 4, type, 4);
    if (n) memcpy(out + 8, data, n);
    put32(out + 8 + n, (uint32_t)crc32(0, out + 4, (uInt)(n + 4)));
    return n + 12;
}

static float alpha(int n, int i, int j) { // share of the pixel inside the shape
    float a = 0;
    for (int k = 0; k < 64; k++)
        a += outline(((i + (k % 8 + .5f) / 8) / n * 2 - 1) / SHAPE, (1 - (j + (k / 8 + .5f) / 8) / n * 2) / SHAPE) < 0;
    return a / 64;
}

static col pixel(int n, int i, int j) { // average of 6x6 samples
    col s = {0, 0, 0};
    for (int k = 0; k < 36; k++) {
        col p = shade(((i + (k % 6 + .5f) / 6) / n * 2 - 1) / SHAPE, (1 - (j + (k / 6 + .5f) / 6) / n * 2) / SHAPE);
        s = add(s, (col){clampf(p.r, 0, 1), clampf(p.g, 0, 1), clampf(p.b, 0, 1)}, 1.f / 36);
    }
    return s;
}

#define SD 128 // larger sizes are enlarged from this one, for the soft low-resolution look
static col small[SD][SD];

static col enlarge(float u, float v) {
    u = clampf(u * SD - .5f, 0, SD - 1.001f); v = clampf(v * SD - .5f, 0, SD - 1.001f);
    int i = (int)u, j = (int)v;
    float a = smooth(0, 1, u - i) * .4f + (u - i) * .6f, b = smooth(0, 1, v - j) * .4f + (v - j) * .6f;
    return mix(mix(small[j][i], small[j][i + 1], a), mix(small[j + 1][i], small[j + 1][i + 1], a), b);
}

static int add_image(FILE *f, const char *type, int n) {
    size_t raw_size = (size_t)n * (4 * (size_t)n + 1);
    uLongf packed_size = compressBound(raw_size);
    unsigned char *raw = malloc(raw_size), *packed = malloc(packed_size), *png = malloc(packed_size + 100), *p = raw;
    if (!raw || !packed || !png) return 0;
    for (int j = 0; j < n; j++) {
        *p++ = 0;
        for (int i = 0; i < n; i++) {
            col c = n < SD ? pixel(n, i, j) : n == SD ? small[j][i] : enlarge((i + .5f) / n, (j + .5f) / n);
            float v[3] = {c.r, c.g, c.b};
            for (int k = 0; k < 3; k++) *p++ = (unsigned char)(clampf(powf(v[k], .88f), 0, 1) * 255 + .5f);
            *p++ = (unsigned char)(alpha(n, i, j) * 255 + .5f);
        }
    }
    if (compress2(packed, &packed_size, raw, raw_size, 9) != Z_OK) return 0;
    unsigned char head[13] = {0}, entry[8];
    put32(head, (uint32_t)n); put32(head + 4, (uint32_t)n); head[8] = 8; head[9] = 6;
    memcpy(png, "\x89PNG\r\n\x1a\n", 8);
    size_t len = 8;
    len += chunk(png + len, "IHDR", head, 13);
    len += chunk(png + len, "IDAT", packed, packed_size);
    len += chunk(png + len, "IEND", NULL, 0);
    memcpy(entry, type, 4); put32(entry + 4, (uint32_t)len + 8);
    int ok = fwrite(entry, 1, 8, f) == 8 && fwrite(png, 1, len, f) == len;
    free(raw); free(packed); free(png);
    return ok;
}

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    FILE *f = fopen(argv[1], "wb");
    if (!f) return 1;
    for (int j = 0; j < SD; j++) for (int i = 0; i < SD; i++) small[j][i] = pixel(SD, i, j);
    static const struct { const char *type; int size; } images[] = {
        {"ic11", 32}, {"ic12", 64}, {"ic07", 128}, {"ic13", 256}, {"ic08", 256}, {"ic14", 512}, {"ic09", 512}, {"ic10", 1024}};
    unsigned char head[8] = "icns";
    int ok = fwrite(head, 1, 8, f) == 8;
    for (int k = 0; k < 8; k++) ok = ok && add_image(f, images[k].type, images[k].size);
    long size = ftell(f);
    put32(head + 4, (uint32_t)size);
    ok = ok && size > 0 && fseek(f, 0, SEEK_SET) == 0 && fwrite(head, 1, 8, f) == 8;
    return fclose(f) == 0 && ok ? 0 : 1;
}
ICON

clang -O2 -Wall -o "$TMP/icon" "$TMP/icon.c" -lz
"$TMP/icon" "$TMP/NagaShift.icns"

# make_app <where> [clang options]: compiles, assembles and signs the app.
make_app() {
  local app="$1"
  shift
  clang -fobjc-arc -O2 -Wall -mmacosx-version-min=11.0 "$@" -o "$TMP/NagaShift" "$TMP/nagashift.m" \
    -framework Cocoa -framework IOKit
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp "$TMP/NagaShift" "$app/Contents/MacOS/NagaShift"
  cp "$TMP/NagaShift.icns" "$app/Contents/Resources/NagaShift.icns"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>NagaShift</string>
<key>CFBundleExecutable</key><string>NagaShift</string>
<key>CFBundleIconFile</key><string>NagaShift</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>NSHumanReadableCopyright</key><string>Copyright © 2026 poyrraz. MIT License.</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSMinimumSystemVersion</key><string>11.0</string>
<key>LSMultipleInstancesProhibited</key><true/>
</dict></plist>
PLIST
  # Shared copies must be readable by every account on the Mac.
  if [ "$MODE" = "package" ]; then chmod -R u=rwX,go=rX "$app"; fi
  # "runtime": stops other programs from injecting code into this app to use its permissions.
  codesign --force --options runtime --sign - --identifier "$ID" "$app"
  codesign --verify --strict "$app"
}

MODE="${1:-install}"
echo "Compiling..."

if [ "$MODE" = "package" ]; then
  STAGE="$TMP/stage"
  mkdir -p "$STAGE" dist
  make_app "$STAGE/NagaShift.app" -arch arm64 -arch x86_64
  ln -s /Applications "$STAGE/Applications"
  cat > "$STAGE/Read Me First.txt" <<'README'
INSTALLING NAGASHIFT

1. Drag NagaShift onto the Applications folder.
   Why: macOS ties permissions to the place an app runs from, so it cannot
   work from this window.

2. Open NagaShift from Applications. macOS will say that it could not check
   the app. Click Done, not Move to Trash.

3. Open System Settings > Privacy & Security, scroll down to Security, click
   Open Anyway and enter your Mac password. The button only stays for about
   an hour after step 2.
   Why: Apple only checks apps from developers who pay for a yearly
   membership. NagaShift is a free project without one, so Apple has not
   checked it. The message does not mean that something bad was found, but it
   does not mean that the app is safe either.
   Only do this if you downloaded NagaShift from github.com/poyrraz. If you
   would rather not, you can read the code there and build the app yourself.

4. Allow NagaShift under both of these. Its window has a button for each.
   Input Monitoring: lets it see which side button of the Naga you press.
   Accessibility: lets it send a mouse button in place of that press.

5. Quit NagaShift and open it once more. macOS only applies the permissions
   to a fresh start.


UPDATING
Use Uninstall NagaShift in the window of the old version first, then install
the new one. macOS sees each version as a new app and asks again.

REMOVING
Open the NagaShift window and click Uninstall NagaShift. Just dragging the
app to the Trash leaves its entries in the permission lists.
README
  chmod 644 "$STAGE/Read Me First.txt"
  # Give the opened disk image the app's icon: a hidden icon file, plus the mark
  # on the disk itself (the "has custom icon" bit) that tells Finder to use it.
  cp "$TMP/NagaShift.icns" "$STAGE/.VolumeIcon.icns"
  chmod 644 "$STAGE/.VolumeIcon.icns"
  hdiutil create -volname "NagaShift $VERSION" -srcfolder "$STAGE" -format UDRW -ov "$TMP/draft.dmg" >/dev/null
  mkdir "$TMP/disk"
  hdiutil attach -nobrowse -noautoopen -mountpoint "$TMP/disk" "$TMP/draft.dmg" >/dev/null
  xattr -wx com.apple.FinderInfo 0000000000000000040000000000000000000000000000000000000000000000 "$TMP/disk"
  for try in 1 2 3 4 5; do # the disk can be busy for a moment
    if hdiutil detach "$TMP/disk" >/dev/null 2>&1; then break; fi
    if [ "$try" = 5 ]; then hdiutil detach -force "$TMP/disk" >/dev/null; else sleep 2; fi
  done
  hdiutil convert "$TMP/draft.dmg" -format UDZO -ov -o dist/NagaShift.dmg >/dev/null
  chmod 644 dist/NagaShift.dmg
  (cd dist && shasum -a 256 NagaShift.dmg > NagaShift.dmg.sha256)
  echo "Made dist/NagaShift.dmg, version $VERSION"
  exit 0
fi

make_app "$TMP/new/NagaShift.app"   # build first, so a failure leaves the old version alone
cleanup                             # any earlier version
mkdir -p "$HOME/Applications"
mv "$TMP/new/NagaShift.app" "$APP"
open "$APP"

cat <<END

Installed. Now turn NagaShift on in System Settings > Privacy & Security:
  1) Input Monitoring  (to see which side button you press)
  2) Accessibility     (to send a mouse button instead)
If it is not listed, add this with +: $APP
After you allow both, quit NagaShift and open it once more. You only need
to do this after installing.
Test: in TextEdit, the Naga's 1 button should now type NOTHING.

To open it later: press Cmd + Space and type NagaShift.
END
