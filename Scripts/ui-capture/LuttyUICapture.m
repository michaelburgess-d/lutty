// Lutty UI capture library. Injected with DYLD_INSERT_LIBRARIES into a separate, hidden Lutty instance by
// Scripts/ui-capture/lutty_ui.py. It lets an agent screenshot Lutty without Screen Recording permission and
// without taking focus from the person using the Mac:
//   - the app captures its own windows (no TCC needed), placed far off-screen;
//   - activation calls are no-ops, so the instance never comes to the front;
//   - menus are never shown: pop-up and context menus are recorded as text and dismissed before display;
//   - camera and microphone report "not determined", so Record never starts a device or prompts;
//   - the Keychain looks empty and can't be written, so no saved key is used and macOS never asks for one.
// Commands arrive one per line in $LUTTY_SNAP_DIR/cmd; results and a log go to $LUTTY_SNAP_DIR.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <AVFoundation/AVFoundation.h>
#import <Security/Security.h>

// Keychain items are stored under a fixed service name, not the bundle ID, so changing the ID doesn't hide them.
static OSStatus emptyCopy(CFDictionaryRef q, CFTypeRef *r) { if (r) *r = NULL; return errSecItemNotFound; }
static OSStatus refuseAdd(CFDictionaryRef q, CFTypeRef *r) { if (r) *r = NULL; return errSecNotAvailable; }
static OSStatus refuseUpdate(CFDictionaryRef q, CFDictionaryRef a) { return errSecNotAvailable; }
static OSStatus refuseDelete(CFDictionaryRef q) { return errSecNotAvailable; }
__attribute__((used, section("__DATA,__interpose"))) static struct { const void *with, *what; } gKeychain[] = {
  { (const void *)emptyCopy, (const void *)SecItemCopyMatching },
  { (const void *)refuseAdd, (const void *)SecItemAdd },
  { (const void *)refuseUpdate, (const void *)SecItemUpdate },
  { (const void *)refuseDelete, (const void *)SecItemDelete },
};

static NSString *gDir;
static NSMenu *gLastMenu;  // the most recently intercepted menu, for `pick`
static int gOffX = -20000;   // unused when parked (default); kept for LUTTY_UI_CAPTURE_PARK=offscreen
static BOOL gParkOffscreen = NO;
static NSInteger gParkLevel;
// Parks the main window so only a 1-point sliver touches the left edge of the main display, at desktop level
// (behind every normal window). A window on no display stops drawing video and Metal layers, so it must touch one.
static NSRect parkedFrame(NSRect f) {
  if (gParkOffscreen) { f.origin.x = gOffX; return f; }
  NSRect screen = NSScreen.screens.firstObject.frame;
  f.origin.x = screen.origin.x - f.size.width + 1;
  return f;
}
static int gMenuCount = 0;
static id gActivity;
typedef CGImageRef (*CreateImageFn)(CGRect, CGWindowListOption, CGWindowID, CGWindowImageOption);
typedef CGImageRef (*CreateImageArrFn)(CGRect, CFArrayRef, CGWindowImageOption);
static CreateImageFn gCreate; static CreateImageArrFn gCreateArr;

static void logmsg(NSString *s) {
  NSString *p = [gDir stringByAppendingPathComponent:@"snap.log"];
  NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:p];
  if (!h) { [[NSFileManager defaultManager] createFileAtPath:p contents:nil attributes:nil]; h = [NSFileHandle fileHandleForWritingAtPath:p]; }
  [h seekToEndOfFile]; [h writeData:[[s stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]]; [h closeFile];
}
static void writePNG(CGImageRef img, NSString *path) {
  if (!img) return;
  NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:img];
  [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
}
static NSArray *ownWindows(void) {
  NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionAll, kCGNullWindowID));
  pid_t me = getpid(); NSMutableArray *out = [NSMutableArray array];
  for (NSDictionary *w in list) {
    if ([w[(id)kCGWindowOwnerPID] intValue] != me) continue;
    CGRect r; CGRectMakeWithDictionaryRepresentation((CFDictionaryRef)w[(id)kCGWindowBounds], &r);
    if (r.size.width < 30 || r.size.height < 20) continue;
    if ([w[(id)kCGWindowAlpha] doubleValue] <= 0) continue;
    // skip windows not ordered in
    NSWindow *nw = [NSApp windowWithWindowNumber:[w[(id)kCGWindowNumber] integerValue]];
    if (nw && !nw.isVisible) continue;
    [out addObject:w];
  }
  return out;
}
static void updateMenuTree(NSMenu *m, int depth) {
  if (!m || depth > 16) return;
  if ([m.delegate respondsToSelector:@selector(menuNeedsUpdate:)]) [m.delegate menuNeedsUpdate:m];
  [m update];
  for (NSMenuItem *it in m.itemArray) {
    if (it.submenu) updateMenuTree(it.submenu, depth + 1);
  }
}
static NSString *formatKeyEquivalent(NSMenuItem *it) {
  NSString *key = it.keyEquivalent;
  if (!key.length) return @"";
  NSEventModifierFlags mask = it.keyEquivalentModifierMask;
  BOOL impliedShift = NO;
  if (key.length == 1) {
    unichar ch = [key characterAtIndex:0];
    if ([[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:ch]) impliedShift = YES;
  }
  NSMutableString *mods = [NSMutableString string];
  if (mask & NSEventModifierFlagControl) [mods appendString:@"⌃"];
  if (mask & NSEventModifierFlagOption) [mods appendString:@"⌥"];
  if ((mask & NSEventModifierFlagShift) || impliedShift) [mods appendString:@"⇧"];
  if (mask & NSEventModifierFlagCommand) [mods appendString:@"⌘"];
  NSString *displayKey = key;
  if (key.length == 1) {
    unichar ch = [key characterAtIndex:0];
    if (ch == '\r' || ch == '\n') displayKey = @"↩";
    else if (ch == 0x1b) displayKey = @"⎋";
    else if (ch == '\t') displayKey = @"⇥";
    else if (ch == ' ') displayKey = @"Space";
    else if (ch == 0x7f || ch == NSBackspaceCharacter) displayKey = @"⌫";
    else if (ch == NSDeleteFunctionKey) displayKey = @"⌦";
    else if (ch == NSLeftArrowFunctionKey) displayKey = @"←";
    else if (ch == NSRightArrowFunctionKey) displayKey = @"→";
    else if (ch == NSUpArrowFunctionKey) displayKey = @"↑";
    else if (ch == NSDownArrowFunctionKey) displayKey = @"↓";
    else displayKey = [key uppercaseString];
  }
  return [NSString stringWithFormat:@" %@%@", mods, displayKey];
}
static NSString *dumpMenu(NSMenu *m, int depth) {
  NSMutableString *s = [NSMutableString string];
  for (NSMenuItem *it in m.itemArray) {
    for (int i=0;i<depth;i++) [s appendString:@"  "];
    if (it.isSeparatorItem) { [s appendString:@"----\n"]; continue; }
    [s appendFormat:@"%@%@%@%@%@\n", it.title.length?it.title:@"(untitled)", it.isEnabled?@"":@" [disabled]", it.state==NSControlStateValueOn?@" [✓]":@"",
       formatKeyEquivalent(it), it.isHidden?@" [hidden]":@""];
    if (it.submenu) [s appendString:dumpMenu(it.submenu, depth+1)];
  }
  return s;
}
static void snap(NSString *name) {
  NSArray *ws = ownWindows();
  NSMutableArray *ids = [NSMutableArray array]; CGRect uni = CGRectNull;
  NSMutableString *info = [NSMutableString string];
  // order: CGWindowList is front-to-back
  for (NSDictionary *w in ws) {
    CGRect r; CGRectMakeWithDictionaryRepresentation((CFDictionaryRef)w[(id)kCGWindowBounds], &r);
    [info appendFormat:@"%@ layer=%@ name=%@ bounds=%@ onscreen=%@\n", w[(id)kCGWindowNumber], w[(id)kCGWindowLayer], w[(id)kCGWindowName], NSStringFromRect(r), w[(id)kCGWindowIsOnscreen]];
    [ids addObject:w[(id)kCGWindowNumber]];
    uni = CGRectUnion(uni, r);
  }
  int idx = 0; int ok = 0; (void)uni;
  for (NSDictionary *w in ws) {
    CGImageRef img = gCreate ? gCreate(CGRectNull, kCGWindowListOptionIncludingWindow, [w[(id)kCGWindowNumber] unsignedIntValue], kCGWindowImageBoundsIgnoreFraming|kCGWindowImageBestResolution) : NULL;
    if (img) { ok++; writePNG(img, [gDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@__w%d.png", name, idx]]); CGImageRelease(img); }
    idx++;
  }
  [info writeToFile:[gDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@__windows.txt", name]] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  logmsg([NSString stringWithFormat:@"snap %@ windows=%lu captured=%d", name, (unsigned long)ws.count, ok]);
}
// The shortcut guide draws its badges in a window as big as the main one and in front of it, which clicks go through.
// Nothing here may choose a window like that, except `snap`.
static NSWindow *mainWindow(void) {
  NSWindow *w = nil;
  for (NSWindow *x in NSApp.windows) if (x.isVisible && !x.ignoresMouseEvents && x.level <= NSNormalWindowLevel + 1 && (!w || x.frame.size.width * x.frame.size.height > w.frame.size.width * w.frame.size.height)) w = x;
  return w;
}
// Posts a mouse event at a point given in window coordinates with a top-left origin (as AX frames are).
static NSTimeInterval gEventTime;
// The button of a synthetic press. +[NSEvent pressedMouseButtons] reads the real mouse, which a synthetic drag never presses,
// so the app would treat the drag as already over.
static BOOL gPressed = NO;
static NSUInteger pressedButtons(id self, SEL _cmd) { return gPressed ? 1 : 0; }
static void postMouse(NSEventType type, NSWindow *w, NSPoint topLeft, NSInteger clicks) {
  if (type == NSEventTypeLeftMouseDown) gPressed = YES; else if (type == NSEventTypeLeftMouseUp) gPressed = NO;
  NSPoint p = NSMakePoint(topLeft.x, w.frame.size.height - topLeft.y);
  gEventTime = MAX(gEventTime + 0.016, [NSProcessInfo processInfo].systemUptime);
  NSEvent *e = [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:gEventTime windowNumber:w.windowNumber
                                   context:nil eventNumber:0 clickCount:clicks pressure:type == NSEventTypeLeftMouseUp ? 0 : 1];
  [NSApp postEvent:e atStart:NO];
}
// The instance is never active, so it has no key window, and the app's shortcuts work only in one. Its main window says
// it is the key window for as long as a synthetic key press lasts.
static NSWindow *gKeyWindow;
static IMP gIsKeyWindow;
static BOOL isKeyWindow(id self, SEL _cmd) { return self == gKeyWindow || ((BOOL (*)(id, SEL))gIsKeyWindow)(self, _cmd); }
// Page shortcuts only work in NSApp.mainWindow, which a hidden copy doesn't have.
static IMP gAppMainWindow;
static NSWindow *appMainWindow(id self, SEL _cmd) { return gKeyWindow ?: ((NSWindow *(*)(id, SEL))gAppMainWindow)(self, _cmd); }
static NSArray<NSValue *> *parsePoints(NSArray<NSString *> *parts, NSUInteger from) {
  NSMutableArray *pts = [NSMutableArray array];
  for (NSUInteger i = from; i < parts.count; i++) {
    NSArray *xy = [parts[i] componentsSeparatedByString:@","];
    if (xy.count == 2) [pts addObject:[NSValue valueWithPoint:NSMakePoint([xy[0] doubleValue], [xy[1] doubleValue])]];
  }
  return pts;
}
static void handle(NSString *line) {
  NSArray *parts = [line componentsSeparatedByString:@" "];
  NSString *cmd = parts.firstObject;
  logmsg([@"> " stringByAppendingString:line]);
  if ([cmd isEqualToString:@"snap"] && parts.count > 1) snap(parts[1]);
  else if ([cmd isEqualToString:@"frame"] && parts.count > 4) {
    NSWindow *w = mainWindow();
    [w setFrame:parkedFrame(NSMakeRect(0,[parts[2] doubleValue],[parts[3] doubleValue],[parts[4] doubleValue])) display:YES];
    logmsg([NSString stringWithFormat:@"frame -> %@", NSStringFromRect(w.frame)]);
  } else if ([cmd isEqualToString:@"unhide"]) {
    [NSApp unhideWithoutActivation];
    for (NSWindow *x in NSApp.windows) if (x.frame.size.width > 600 && !x.ignoresMouseEvents) [x orderBack:nil];
    logmsg(@"unhidden");
  } else if ([cmd isEqualToString:@"back"]) {
    for (NSWindow *x in NSApp.windows) if (x.isVisible && !x.ignoresMouseEvents) [x orderBack:nil];
  } else if ([cmd isEqualToString:@"windows"]) {
    NSMutableString *s=[NSMutableString string];
    for (NSWindow *x in NSApp.windows) [s appendFormat:@"%ld %@ vis=%d %@ %@\n",(long)x.windowNumber,NSStringFromClass(x.class),x.isVisible,NSStringFromRect(x.frame),x.title];
    logmsg(s);
  } else if ([cmd isEqualToString:@"scroll"]) {
    // scroll PAGE: pages the inspector's scroll view (the tallest inspector-width one, on either side of the window).
    NSInteger page = parts.count > 1 ? [parts[1] integerValue] : 0;
    NSWindow *w = mainWindow();
    NSMutableArray *stack = [NSMutableArray arrayWithObject:w.contentView]; NSScrollView *best = nil;
    while (stack.count) {
      NSView *v = stack.lastObject; [stack removeLastObject];
      if (v.isHiddenOrHasHiddenAncestor) continue;
      if ([v isKindOfClass:[NSScrollView class]]) {
        NSRect r = [v convertRect:v.bounds toView:nil];
        if (r.size.width > 200 && r.size.width < 560 && r.size.height > 300 && (!best || r.size.height > best.frame.size.height)) best = (NSScrollView *)v;
      }
      [stack addObjectsFromArray:v.subviews];
    }
    NSString *result = @"0/0";
    if (best) {
      NSClipView *clip = best.contentView; CGFloat docH = best.documentView.frame.size.height, visH = clip.bounds.size.height, step = visH * 0.9;
      NSInteger pages = docH <= visH ? 1 : (NSInteger)ceil((docH - visH) / step) + 1;
      CGFloat y = MIN(page * step, MAX(0, docH - visH));
      if (!best.documentView.isFlipped) y = MAX(0, docH - visH) - y;
      [clip scrollToPoint:NSMakePoint(clip.bounds.origin.x, y)]; [best reflectScrolledClipView:clip];
      result = [NSString stringWithFormat:@"%ld/%ld", (long)MIN(page + 1, pages), (long)pages];
    }
    [result writeToFile:[gDir stringByAppendingPathComponent:@"scroll.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    logmsg([@"scroll " stringByAppendingString:result]);
  } else if ([cmd isEqualToString:@"pick"] && line.length > 5) {
    // pick Title > Submenu title > Item: performs an item of the last intercepted menu without showing it.
    NSArray *path = [[line substringFromIndex:5] componentsSeparatedByString:@" > "];
    NSMenu *m = gLastMenu; NSString *result = @"no menu";
    for (NSUInteger i = 0; m && i < path.count; i++) {
      if ([m.delegate respondsToSelector:@selector(menuNeedsUpdate:)]) [m.delegate menuNeedsUpdate:m];
      [m update];
      NSInteger idx = [m indexOfItemWithTitle:path[i]];
      if (idx < 0 && [path[i] hasSuffix:@"*"]) {  // "Speed*" matches the first item whose title starts with "Speed"
        NSString *prefix = [path[i] substringToIndex:[path[i] length] - 1];
        for (NSInteger k = 0; k < m.numberOfItems; k++) if ([[m itemAtIndex:k].title hasPrefix:prefix]) { idx = k; break; }
      }
      if (idx < 0) { result = [NSString stringWithFormat:@"no item '%@'", path[i]]; break; }
      NSMenuItem *item = [m itemAtIndex:idx];
      if (i + 1 < path.count) { m = item.submenu; continue; }
      if (!item.isEnabled) { result = [NSString stringWithFormat:@"disabled '%@'", path[i]]; break; }
      [m performActionForItemAtIndex:idx]; result = [NSString stringWithFormat:@"picked '%@'", path[i]];
    }
    [result writeToFile:[gDir stringByAppendingPathComponent:@"pick.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    logmsg(result);
  } else if ([cmd isEqualToString:@"click"] && parts.count > 2) {
    // click X Y [clicks]: window coordinates, top-left origin.
    NSWindow *w = mainWindow(); NSPoint pt = NSMakePoint([parts[1] doubleValue], [parts[2] doubleValue]);
    NSInteger n = parts.count > 3 ? [parts[3] integerValue] : 1;
    for (NSInteger i = 1; i <= n; i++) { postMouse(NSEventTypeLeftMouseDown, w, pt, i); postMouse(NSEventTypeLeftMouseUp, w, pt, i); }
  } else if ([cmd isEqualToString:@"drag"] && parts.count > 2) {
    // drag X1,Y1 X2,Y2 ...: a pressed drag through the points (window coordinates, top-left origin), 8 steps per leg.
    NSWindow *w = mainWindow(); NSArray *pts = parsePoints(parts, 1);
    if (pts.count >= 2) {
      postMouse(NSEventTypeLeftMouseDown, w, [pts[0] pointValue], 1);
      for (NSUInteger i = 1; i < pts.count; i++) {
        NSPoint a = [pts[i-1] pointValue], b = [pts[i] pointValue];
        for (int k = 1; k <= 8; k++) postMouse(NSEventTypeLeftMouseDragged, w, NSMakePoint(a.x + (b.x - a.x) * k / 8.0, a.y + (b.y - a.y) * k / 8.0), 1);
      }
      postMouse(NSEventTypeLeftMouseUp, w, [pts.lastObject pointValue], 1);
    }
  } else if ([cmd isEqualToString:@"pdrag"] && parts.count > 3) {
    // pdrag MS X1,Y1 X2,Y2 ...: a pressed drag with one event every MS milliseconds, so the app draws between events.
    NSWindow *w = mainWindow(); NSArray *pts = parsePoints(parts, 2); double step = [parts[1] doubleValue] / 1000.0;
    if (pts.count >= 2) {
      for (NSUInteger i = 0; i <= pts.count; i++) {
        NSEventType type = i == 0 ? NSEventTypeLeftMouseDown : i == pts.count ? NSEventTypeLeftMouseUp : NSEventTypeLeftMouseDragged;
        NSPoint pt = [pts[MIN(i, pts.count - 1)] pointValue];
        // A timer in common modes still fires while a control tracks the mouse in its own event loop.
        [NSRunLoop.mainRunLoop addTimer:[NSTimer timerWithTimeInterval:i * step repeats:NO block:^(NSTimer *t) { postMouse(type, w, pt, 1); }] forMode:NSRunLoopCommonModes];
      }
    }
  } else if ([cmd isEqualToString:@"key"] && parts.count > 2) {
    // key KEYCODE CHARS [cmd|shift|opt|down|up ...]: a key press in the main window. `key 44 ? shift` is ?, and
    // `key 6 z down` holds Z until `key 6 z up`.
    NSEventModifierFlags mods = 0;
    NSArray *halves = [parts containsObject:@"down"] ? @[@YES] : [parts containsObject:@"up"] ? @[@NO] : @[@YES, @NO];
    for (NSUInteger i = 3; i < parts.count; i++) {
      if ([parts[i] isEqualToString:@"cmd"]) mods |= NSEventModifierFlagCommand;
      if ([parts[i] isEqualToString:@"shift"]) mods |= NSEventModifierFlagShift;
      if ([parts[i] isEqualToString:@"opt"]) mods |= NSEventModifierFlagOption;
    }
    NSString *chars = [parts[2] isEqualToString:@"space"] ? @" " : parts[2];
    NSWindow *w = gKeyWindow = mainWindow();
    for (NSNumber *down in halves) {
      NSEvent *e = [NSEvent keyEventWithType:down.boolValue ? NSEventTypeKeyDown : NSEventTypeKeyUp location:NSZeroPoint modifierFlags:mods timestamp:0
        windowNumber:w.windowNumber context:nil characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:(unsigned short)[parts[1] intValue]];
      [NSApp sendEvent:e];
    }
    gKeyWindow = nil;
  } else if ([cmd isEqualToString:@"repeat"] && parts.count > 4) {
    // repeat TIMES MILLISECONDS KEYCODE CHARS [cmd|shift|opt ...]: the same key at a steady pace, without accessibility.
    NSInteger times = [parts[1] integerValue];
    NSString *line = [@"key " stringByAppendingString:[[parts subarrayWithRange:NSMakeRange(3, parts.count - 3)] componentsJoinedByString:@" "]];
    for (NSInteger i = 0; i < times; i++) {
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, i * [parts[2] longLongValue] * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ handle(line); });
    }
  } else if ([cmd isEqualToString:@"escape"]) {
    NSWindow *target = nil;
    for (NSWindow *x in NSApp.orderedWindows) if (x.isVisible && !x.ignoresMouseEvents) { target = x; break; }
    for (NSNumber *down in @[@YES, @NO]) {
      NSEvent *e = [NSEvent keyEventWithType:down.boolValue ? NSEventTypeKeyDown : NSEventTypeKeyUp location:NSZeroPoint modifierFlags:0 timestamp:0
        windowNumber:target.windowNumber context:nil characters:@"\x1b" charactersIgnoringModifiers:@"\x1b" isARepeat:NO keyCode:53];
      [NSApp postEvent:e atStart:NO];
    }
    logmsg([NSString stringWithFormat:@"escape -> %@", NSStringFromClass(target.class)]);
  } else if ([cmd isEqualToString:@"closepopovers"]) {
    for (NSWindow *x in NSApp.windows) if (x.isVisible && [NSStringFromClass(x.class) containsString:@"Popover"]) [x close];
    logmsg(@"closepopovers");
  } else if ([cmd isEqualToString:@"mainmenu"]) {
    gLastMenu = NSApp.mainMenu;  // so `pick View > …` works after this
    updateMenuTree(NSApp.mainMenu, 0);
    [dumpMenu(NSApp.mainMenu,0) writeToFile:[gDir stringByAppendingPathComponent:@"mainmenu__menu.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    logmsg(@"mainmenu dumped");
  }
}
static void poll(void) {
  NSString *p = [gDir stringByAppendingPathComponent:@"cmd"];
  NSString *s = [NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:nil];
  if (s.length) {
    [[NSFileManager defaultManager] removeItemAtPath:p error:nil];
    for (NSString *l in [s componentsSeparatedByString:@"\n"]) if (l.length) { @try { handle(l); } @catch (NSException *e) { logmsg(e.reason); } logmsg([@"done " stringByAppendingString:l]); }
  }
}

static void recordMenu(NSMenu *m) {
  gLastMenu = m;
  int c = ++gMenuCount;
  NSString *nm = [NSString stringWithContentsOfFile:[gDir stringByAppendingPathComponent:@"menuname"] encoding:NSUTF8StringEncoding error:nil];
  nm = nm.length ? [nm stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : [NSString stringWithFormat:@"menu%d", c];
  [[NSFileManager defaultManager] removeItemAtPath:[gDir stringByAppendingPathComponent:@"menuname"] error:nil];
  updateMenuTree(m, 0);
  [dumpMenu(m,0) writeToFile:[gDir stringByAppendingPathComponent:[nm stringByAppendingString:@"__menu.txt"]] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  logmsg([NSString stringWithFormat:@"menu %@ items=%ld", nm, (long)m.numberOfItems]);
}
static BOOL fakePopUp(id self, SEL _cmd, NSMenuItem *item, NSPoint loc, NSView *view) { recordMenu(self); return NO; }
static void fakeContext(id self, SEL _cmd, NSMenu *menu, NSEvent *ev, NSView *view) { recordMenu(menu); }
static void fakeContextFont(id self, SEL _cmd, NSMenu *menu, NSEvent *ev, NSView *view, NSFont *f) { recordMenu(menu); }
static void fakeCellClick(id self, SEL _cmd, NSRect f, NSView *v) { NSMenu *m = [self menu]; if (m) recordMenu(m); }
static BOOL fakeImplPopUp(id self, SEL _cmd, NSMenu *menu) { if ([menu isKindOfClass:[NSMenu class]]) recordMenu(menu); return NO; }
static NSInteger fakeAVStatus(id self, SEL _cmd, AVMediaType t) { return AVAuthorizationStatusNotDetermined; }
static void fakeAVRequest(id self, SEL _cmd, AVMediaType t, void (^handler)(BOOL)) { if (handler) handler(NO); }
static BOOL yesFirstMouse(id self, SEL _cmd, NSEvent *e) { return YES; }
// The instance never activates, so AppKit would swallow every synthetic click as an "activate the window" click.
// Make every view accept the first mouse so `click` and `drag` reach brushes, rulers and canvases.
static void acceptFirstMouseEverywhere(void) {
  SEL sel = @selector(acceptsFirstMouse:);
  int n = objc_getClassList(NULL, 0); Class *classes = (Class *)malloc(sizeof(Class) * n); n = objc_getClassList(classes, n);
  for (int i = 0; i < n; i++) {
    unsigned int count = 0; Method *methods = class_copyMethodList(classes[i], &count);
    for (unsigned int k = 0; k < count; k++) if (method_getName(methods[k]) == sel) { method_setImplementation(methods[k], (IMP)yesFirstMouse); break; }
    free(methods);
  }
  free(classes);
}
static NSRect passFrame(id self, SEL _cmd, NSRect r, NSScreen *sc) { return r; }
// no-op activation so we never steal focus
static void noop(id self, SEL _cmd, ...) {}
// The capture's menu bar icon would sit in the person's own menu bar beside the real one, and a click on it lands in the capture.
static IMP gStatusItem;
static id hiddenStatusItem(id self, SEL _cmd, CGFloat length) {
  NSStatusItem *item = ((id (*)(id, SEL, CGFloat))gStatusItem)(self, _cmd, length);
  item.visible = NO;
  return item;
}
__attribute__((constructor)) static void init(void) {
  gDir = [[NSProcessInfo processInfo].environment[@"LUTTY_SNAP_DIR"] copy];
  if (!gDir) return;
  gParkOffscreen = [[NSProcessInfo processInfo].environment[@"LUTTY_UI_CAPTURE_PARK"] isEqualToString:@"offscreen"];
  gParkLevel = CGWindowLevelForKey(kCGDesktopWindowLevelKey) + 1;
  gCreate = (CreateImageFn)dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
  gCreateArr = (CreateImageArrFn)dlsym(RTLD_DEFAULT, "CGWindowListCreateImageFromArray");
  Class app = [NSApplication class];
  for (NSString *sel in @[@"activateIgnoringOtherApps:", @"activate"]) {
    Method m = class_getInstanceMethod(app, NSSelectorFromString(sel)); if (m) method_setImplementation(m, (IMP)noop);
  }
  for (NSString *sel in @[@"activateWithOptions:", @"activateFromApplication:options:"]) {
    Method m = class_getInstanceMethod([NSRunningApplication class], NSSelectorFromString(sel)); if (m) method_setImplementation(m, (IMP)noop);
  }
  for (NSString *sel in @[@"yieldActivationToApplication:", @"yieldActivationToApplicationWithBundleIdentifier:", @"requestUserAttention:"]) {
    Method m = class_getInstanceMethod(app, NSSelectorFromString(sel)); if (m) method_setImplementation(m, (IMP)noop);
  }
  gStatusItem = method_setImplementation(class_getInstanceMethod([NSStatusBar class], @selector(statusItemWithLength:)), (IMP)hiddenStatusItem);
  method_setImplementation(class_getClassMethod([NSEvent class], @selector(pressedMouseButtons)), (IMP)pressedButtons);
  method_setImplementation(class_getInstanceMethod([NSMenu class], @selector(popUpMenuPositioningItem:atLocation:inView:)), (IMP)fakePopUp);
  method_setImplementation(class_getClassMethod([NSMenu class], @selector(popUpContextMenu:withEvent:forView:)), (IMP)fakeContext);
  method_setImplementation(class_getClassMethod([NSMenu class], @selector(popUpContextMenu:withEvent:forView:withFont:)), (IMP)fakeContextFont);
  gIsKeyWindow = method_setImplementation(class_getInstanceMethod([NSWindow class], @selector(isKeyWindow)), (IMP)isKeyWindow);
  gAppMainWindow = method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(mainWindow)), (IMP)appMainWindow);
  method_setImplementation(class_getInstanceMethod([NSWindow class], @selector(constrainFrameRect:toScreen:)), (IMP)passFrame);
  method_setImplementation(class_getInstanceMethod([NSPopUpButtonCell class], @selector(performClickWithFrame:inView:)), (IMP)fakeCellClick);
  method_setImplementation(class_getInstanceMethod([NSPopUpButtonCell class], @selector(attachPopUpWithFrame:inView:)), (IMP)fakeCellClick);
  { Class c = NSClassFromString(@"NSCocoaMenuImpl"); SEL sel = NSSelectorFromString(@"popUpMenu:atLocation:width:view:selectedItemIndexProvider:font:positioningRect:flags:options:");
    Method m = c ? class_getInstanceMethod(c, sel) : NULL; if (m) method_setImplementation(m, (IMP)fakeImplPopUp); else logmsg(@"NSCocoaMenuImpl popUp not found"); }
  if (![[NSProcessInfo processInfo].environment[@"LUTTY_UI_CAPTURE_ALLOW_DEVICES"] isEqualToString:@"1"]) {
    // Never switch on a camera or microphone, and never raise a permission prompt.
    method_setImplementation(class_getClassMethod([AVCaptureDevice class], @selector(authorizationStatusForMediaType:)), (IMP)fakeAVStatus);
    method_setImplementation(class_getClassMethod([AVCaptureDevice class], @selector(requestAccessForMediaType:completionHandler:)), (IMP)fakeAVRequest);
  }
  [[NSNotificationCenter defaultCenter] addObserverForName:NSWindowDidUpdateNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    NSWindow *w = n.object;
    if (w.frame.size.width > 600 && !(w.styleMask & NSWindowStyleMaskFullScreen) && w.parentWindow == nil &&
        (w.level == NSNormalWindowLevel || w.level == gParkLevel) && fabs(w.frame.origin.x - parkedFrame(w.frame).origin.x) > 0.5) {
      [w setFrame:parkedFrame(w.frame) display:NO];
      if (!gParkOffscreen) w.level = gParkLevel;
    }
  }];
  dispatch_async(dispatch_get_main_queue(), ^{
    acceptFirstMouseEverywhere();  // after SwiftUI and the app's classes have loaded
    gActivity = [[NSProcessInfo processInfo] beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep|NSActivityLatencyCritical reason:@"snap"];
    logmsg([NSString stringWithFormat:@"loaded pid=%d create=%p", getpid(), gCreate]);
    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(t, DISPATCH_TIME_NOW, 150*NSEC_PER_MSEC, 20*NSEC_PER_MSEC);
    dispatch_source_set_event_handler(t, ^{ poll(); });
    dispatch_resume(t);
    static dispatch_source_t keep; keep = t;
    [[NSNotificationCenter defaultCenter] addObserverForName:NSMenuDidBeginTrackingNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
      NSMenu *m = n.object; if (m == NSApp.mainMenu || m.supermenu) return;
      recordMenu(m); [m cancelTrackingWithoutAnimation];
      logmsg(@"WARNING: a real menu began tracking and was cancelled (new pop-up path; add it to the interceptors)");
    }];
  });
}
