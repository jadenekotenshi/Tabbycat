/*
 * Tabbycat.m -- the shelf on OPENSTEP 4.2.  The NeXTSTEP 3.3 version is ../nextstep/Tabbycat.m; what
 * the shelf holds and where things are is in ../core/shelf.c, and the drawing in ../ui/draw.m.
 */
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <AppKit/psops.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/types.h>
#include <sys/stat.h>
#include "../core/shelf.h"
#include "../core/track.h"
#include "../ui/draw.h"

#define VERSION "0.3"
#define HOVER   0.6             /* seconds over a tab, while dragging, before it comes to the front */
#define WATCH   3.0             /* seconds between looks at whether the files are still there */
#define SLICE   40              /* a search for a lost one works this many milliseconds, */
#define PAUSE   0.1             /* then lets others have the machine this many seconds */

extern int access(const char *path, int mode);
extern int mkdir(const char *path, int mode);

static shelf *sh;
static NSFont *fonts[2];
static NSMutableDictionary *icons;      /* path -> NSImage */
static NSMutableSet *stale;             /* paths whose icon was asked for while the file was missing */

/* A drag over the shelf is in progress.  The Workspace Manager is then waiting for our answer, and a
 * question to it (what is the icon of ...?) would leave each waiting for the other until one gives
 * up, half a minute later.  So nothing is asked before the drag is over; see -settle:. */
static BOOL dragging = NO;
static BOOL clicking = NO;              /* in -mouseDown:, which remembers an item by its place */
static NSMutableArray *opens;           /* application, file, application, file: for after the drag */

static NSImage *icon_for(NSString *path)
{
    NSImage *im = [icons objectForKey:path];

    if (!im && !dragging) {
        im = [[NSWorkspace sharedWorkspace] iconForFile:path];
        if (im) [icons setObject:im forKey:path];
    }
    return im;
}

/* ---- what draw.m asks for ---- */

static void use_font(int which) { [fonts[which] set]; }

static float text_width(int which, const char *text, int n)
{
    return [fonts[which] widthOfString:[NSString stringWithCString:text length:n]];
}

static int file_exists(const char *path) { return access(path, 0) == 0; }

static void draw_icon(const char *path, int x, int y, int ghost)
{
    NSString *p = [NSString stringWithCString:path];
    NSImage *im;

    if (ghost) [stale addObject:p];
    else if (!dragging && [stale containsObject:p]) {           /* the file is back */
        [stale removeObject:p];
        [icons removeObjectForKey:p];
    }
    im = icon_for(p);
    if (ghost) [im dissolveToPoint:NSMakePoint(x, y) fraction:0.33];
    else [im compositeToPoint:NSMakePoint(x, y) operation:NSCompositeSourceOver];
}

static dr_front front = { use_font, text_width, file_exists, draw_icon };

/* ---- a click on the shelf leaves the keyboard where it is ---- */

@interface ShelfPanel : NSPanel
{
}
@end

@implementation ShelfPanel
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

/* ---- the view ---- */

@interface ShelfView : NSView
{
    int selected;               /* item of the current tab, or -1 */
    int dropTab, dropSlot;      /* where a drag would land, or -1 */
    int dropApp;                /* or the application that would open it, or -1 */
    BOOL over;                  /* a drag is over the shelf now */
    BOOL carriesApp;            /* and there is an application in it */
    sh_search *search;          /* for files that have been moved, or NULL */
    int slices;                 /* of it since the last look at the others */
    int dragTab, dragItem;      /* the item being dragged from here, or -1 */
    int hoverTab;
    NSTimeInterval hoverSince;
}
- (int)selected;
- (void)changed;                /* save, and show it */
- (void)settleSoon:(NSTimeInterval)delay;
- (void)openDropped;
- (void)watch:(id)sender;
- (void)resize;
- (void)selectTab:(int)t;
- (void)openItem:(int)i;
@end

@interface Controller : NSObject
{
    NSPanel *namePanel;
    NSTextField *nameField;
    id frontItem;
}
- (void)newTab:(id)sender;
- (void)removeTab:(id)sender;
- (void)buildMenu;
- (void)start;
@end

static ShelfPanel *panel;
static ShelfView *view;
static Controller *controller;
static NSString *shelfFile;

@implementation ShelfView

- (id)initWithFrame:(NSRect)f
{
    self = [super initWithFrame:f];
    selected = dropTab = dropSlot = dropApp = dragTab = dragItem = hoverTab = -1;
    [self registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
    return self;
}

- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (int)selected { return selected; }

- (void)drawRect:(NSRect)r { dr_shelf(sh, &front, dropApp >= 0 ? dropApp : selected, dropTab, dropSlot); }

- (void)changed
{
    static BOOL told = NO;

    if (selected >= sh->tabs[sh->current].nitems) selected = -1;
    [self setNeedsDisplay:YES];
    sh_note(sh);
    if (!sh_save(sh, [shelfFile cString]) && !told && !dragging) {
        told = YES;             /* once is enough */
        NSRunAlertPanel(@"Tabbycat", @"The shelf could not be saved in %@.", @"OK", nil, nil, shelfFile);
    }
}

/* Looks whether the files are still where they were, and for those that are not. */
- (void)watch:(id)sender
{
    int r, n = 0;

    if (!dragging && !over && !clicking) {
        if (!search || ++slices * PAUSE >= WATCH) {
            slices = 0;
            r = sh_watch(sh);
            if (search && (r & SH_NEW)) { sh_search_free(search); search = NULL; }
            if (!search && (r & SH_LOST)) search = sh_search_new(sh);
            if (r & SH_SAVE) [self changed];
            else if (r & SH_SEEN) [self setNeedsDisplay:YES];
        }
        if (search && !sh_search_step(search, sh, SLICE, &n)) {
            sh_search_free(search);
            search = NULL;
            if (!n) sh_save(sh, [shelfFile cString]);     /* that it was not found */
        }
        if (n) { selected = -1; [self changed]; }
    }
    [self performSelector:@selector(watch:) withObject:nil afterDelay:search ? PAUSE : WATCH];
}

- (void)resize
{
    NSRect s = [[NSScreen mainScreen] frame];

    sh->width = (int)s.size.width - SH_DOCK_W;
    sh_select_tab(sh, sh->current);             /* scrolls back if more fit now */
    [panel setFrame:NSMakeRect(s.origin.x, s.origin.y + SH_ROW_H, sh->width, sh_height(sh)) display:YES];
}

- (void)selectTab:(int)t
{
    if (t != sh->current) selected = -1;
    if (sh_select_tab(sh, t)) [self changed];
}

- (void)openItem:(int)i
{
    NSString *p;
    BOOL ok;

    if (i < 0 || i >= sh->tabs[sh->current].nitems) return;
    p = [NSString stringWithCString:sh->tabs[sh->current].items[i].path];
    if (!file_exists([p cString])) {            /* look for it once more */
        sh_retry(sh);
        NSBeep();
        return;
    }
    if (sh_is_app([p cString])) ok = [[NSWorkspace sharedWorkspace] launchApplication:p];
    else ok = [[NSWorkspace sharedWorkspace] openFile:p];
    if (!ok) NSBeep();
    else [NSApp deactivate];                    /* the other application's turn */
}

/* ---- dragging from the shelf ---- */

- (void)dragItem:(int)i event:(NSEvent *)down to:(NSPoint)now
{
    NSPasteboard *pb = [NSPasteboard pasteboardWithName:NSDragPboard];
    NSString *path = [NSString stringWithCString:sh->tabs[sh->current].items[i].path];
    NSPoint start = [self convertPoint:[down locationInWindow] fromView:nil];
    NSImage *im = icon_for(path);
    sh_rect r;

    if (!im) return;
    sh_item_rect(sh, i, &r);
    dragTab = sh->current;
    dragItem = i;
    [pb declareTypes:[NSArray arrayWithObject:NSFilenamesPboardType] owner:nil];
    [pb setPropertyList:[NSArray arrayWithObject:path] forType:NSFilenamesPboardType];
    dragging = YES;
    [self dragImage:im at:NSMakePoint(r.x + (r.w - SH_ICON) / 2, SH_ICON_Y)
          offset:NSMakeSize(now.x - start.x, now.y - start.y)
          event:down pasteboard:pb source:self slideBack:NO];
    dragItem = dragTab = -1;
    [self settleSoon:0.5];
}

- (unsigned int)draggingSourceOperationMaskForLocal:(BOOL)local { return NSDragOperationAll; }

/* Dropped where nothing takes it: gone from the shelf, as from the Dock.  The file is not touched. */
- (void)draggedImage:(NSImage *)image endedAt:(NSPoint)p deposited:(BOOL)taken
{
    int t = dragTab, i = dragItem;

    dragTab = dragItem = -1;
    if (taken || t < 0 || NSPointInRect(p, [panel frame])) return;
    sh_remove(sh, t, i);
    selected = -1;
    [self changed];
}

/* ---- dragging to the shelf ---- */

- (unsigned int)track:(id <NSDraggingInfo>)sender
{
    NSPoint p = [self convertPoint:[sender draggingLocation] fromView:nil];
    unsigned int mask = [sender draggingSourceOperationMask];
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    int i, tab = -1, slot = -1, app = -1;

    if (![[sender draggingPasteboard] availableTypeFromArray:[NSArray arrayWithObject:NSFilenamesPboardType]])
        return NSDragOperationNone;
    if (sh_hit(sh, (int)p.x, (int)p.y, &i) == SH_TAB) {
        tab = i;
        if (hoverTab != i) { hoverTab = i; hoverSince = now; }
        else if (i != sh->current && now - hoverSince > HOVER) [self selectTab:i];
    } else {
        hoverTab = -1;
        if (sh->collapsed) tab = sh->current;
        else {
            /* applications are never opened with each other, so that they can be rearranged */
            if (!carriesApp) app = sh_drop_app(sh, (int)p.x, (int)p.y);
            if (app >= 0 && !file_exists(sh->tabs[sh->current].items[app].path)) app = -1;
            if (app < 0) slot = sh_drop_slot(sh, (int)p.x);
        }
    }
    if (tab != dropTab || slot != dropSlot || app != dropApp) {
        dropApp = app;
        dropTab = tab;
        dropSlot = slot;
        [self display];
    }
    /* the file itself stays where it is, whatever the cursor says */
    if (mask & NSDragOperationGeneric) return NSDragOperationGeneric;
    if (mask & NSDragOperationLink) return NSDragOperationLink;
    return mask & NSDragOperationCopy;
}

/* after the drag: the Workspace Manager may be asked again */
- (void)settle:(id)sender
{
    if (over) return;                           /* the next drag is here already: it settles too */
    dragging = NO;
    [self changed];
    [self openDropped];
}

- (void)openDropped
{
    NSArray *todo = [opens autorelease];
    BOOL some = NO, all = YES;
    unsigned k;

    opens = [[NSMutableArray alloc] init];
    if (![todo count]) return;
    [NSApp activateIgnoringOtherApps:YES];      /* only the active application can give its turn away */
    for (k = 0; k + 1 < [todo count]; k += 2) {
        if ([[NSWorkspace sharedWorkspace] openFile:[todo objectAtIndex:k + 1]
                                           withApplication:[todo objectAtIndex:k]]) some = YES;
        else all = NO;
    }
    if (!all) NSBeep();
    if (some) [NSApp deactivate];
}

- (void)settleSoon:(NSTimeInterval)delay
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(settle:) object:nil];
    [self performSelector:@selector(settle:) withObject:nil afterDelay:delay];
}

- (void)endTracking
{
    over = NO;
    dropTab = dropSlot = dropApp = hoverTab = -1;
    [self setNeedsDisplay:YES];
}

- (unsigned int)draggingEntered:(id <NSDraggingInfo>)sender
{
    NSArray *paths = [[sender draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    unsigned k;

    dragging = over = YES;
    carriesApp = NO;
    for (k = 0; k < [paths count]; k++)
        if (sh_is_app([[paths objectAtIndex:k] cString])) carriesApp = YES;
    hoverTab = -1;
    return [self track:sender];
}

- (unsigned int)draggingUpdated:(id <NSDraggingInfo>)sender { return [self track:sender]; }

- (void)draggingExited:(id <NSDraggingInfo>)sender
{
    [self endTracking];
    if (dragItem < 0) [self settleSoon:0.1];    /* else the drag is ours, and goes on */
}

- (BOOL)prepareForDragOperation:(id <NSDraggingInfo>)sender { return YES; }

- (BOOL)performDragOperation:(id <NSDraggingInfo>)sender
{
    NSArray *paths = [[sender draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    int t = dropTab >= 0 ? dropTab : sh->current;
    int at = dropTab >= 0 ? -1 : dropSlot;
    BOOL ok = NO;
    unsigned k;

    if (dropApp >= 0) {                         /* the shelf stays as it is */
        NSString *app = [NSString stringWithCString:sh->tabs[sh->current].items[dropApp].path];

        for (k = 0; k < [paths count]; k++) {
            [opens addObject:app];
            [opens addObject:[paths objectAtIndex:k]];
            ok = YES;
        }
    } else if ([sender draggingSource] == self && dragItem >= 0) {
        ok = sh_move(sh, dragTab, dragItem, t, at);
    } else {
        for (k = 0; k < [paths count]; k++) {
            const char *c = [[paths objectAtIndex:k] cString];

            if (sh_put(sh, t, c, at)) {
                ok = YES;
                if (at >= 0) at = sh_find(sh, t, c) + 1;
            }
        }
    }
    selected = -1;
    [self endTracking];
    if (dragItem < 0) [self settleSoon:0.1];    /* our own drag settles when it returns */
    return ok;
}

- (void)concludeDragOperation:(id <NSDraggingInfo>)sender { }

/* ---- the mouse ---- */

- (void)mouseDown:(NSEvent *)e
{
    NSPoint start = [self convertPoint:[e locationInWindow] fromView:nil], p;
    NSEvent *n;
    int i;

    switch (sh_hit(sh, (int)start.x, (int)start.y, &i)) {
    case SH_PLUS:
        [controller newTab:self];
        break;
    case SH_TAB:                /* the front tab folds the shelf up and down */
        if (sh->collapsed || i == sh->current) {
            sh->collapsed = !sh->collapsed;
            [self selectTab:i];
            [self resize];
        } else [self selectTab:i];
        break;
    case SH_LEFT:
        sh_scroll(sh, -(sh_visible(sh) - 1));
        [self setNeedsDisplay:YES];
        break;
    case SH_RIGHT:
        sh_scroll(sh, sh_visible(sh) - 1);
        [self setNeedsDisplay:YES];
        break;
    case SH_ITEM:
        selected = i;
        [self display];
        if ([e clickCount] >= 2) { [self openItem:i]; break; }
        clicking = YES;
        for (;;) {
            n = [[self window] nextEventMatchingMask:(NSLeftMouseDraggedMask | NSLeftMouseUpMask)];
            if ([n type] == NSLeftMouseUp) break;
            p = [self convertPoint:[n locationInWindow] fromView:nil];
            if (p.x - start.x > 4 || start.x - p.x > 4 || p.y - start.y > 4 || start.y - p.y > 4) {
                [self dragItem:i event:e to:p];
                break;
            }
        }
        clicking = NO;
        break;
    default:
        selected = -1;
        [self setNeedsDisplay:YES];
    }
}
@end

/* ---- menus and panels ---- */

@implementation Controller

- (void)buildNamePanel
{
    NSTextField *l;
    NSButton *b;

    namePanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 300, 96) styleMask:NSTitledWindowMask
                                 backing:NSBackingStoreBuffered defer:YES];
    [namePanel setReleasedWhenClosed:NO];
    l = [[NSTextField alloc] initWithFrame:NSMakeRect(10, 60, 50, 18)];
    [l setStringValue:@"Name:"];
    [l setEditable:NO];
    [l setSelectable:NO];
    [l setBezeled:NO];
    [l setDrawsBackground:NO];
    [[namePanel contentView] addSubview:[l autorelease]];
    nameField = [[NSTextField alloc] initWithFrame:NSMakeRect(62, 57, 228, 22)];
    [nameField setTarget:self];
    [nameField setAction:@selector(nameOK:)];
    [[namePanel contentView] addSubview:nameField];
    b = [[NSButton alloc] initWithFrame:NSMakeRect(136, 12, 74, 26)];
    [b setTitle:@"Cancel"];
    [b setTarget:self];
    [b setAction:@selector(nameCancel:)];
    [[namePanel contentView] addSubview:[b autorelease]];
    b = [[NSButton alloc] initWithFrame:NSMakeRect(216, 12, 74, 26)];
    [b setTitle:@"OK"];
    [b setTarget:self];
    [b setAction:@selector(nameOK:)];
    [[namePanel contentView] addSubview:[b autorelease]];
}

- (void)nameOK:(id)sender { [NSApp stopModalWithCode:1]; }
- (void)nameCancel:(id)sender { [NSApp stopModalWithCode:0]; }

/* nil if cancelled or empty */
- (NSString *)askName:(NSString *)old title:(NSString *)title
{
    int r;

    if (!namePanel) [self buildNamePanel];
    [namePanel setTitle:title];
    [nameField setStringValue:old];
    [NSApp activateIgnoringOtherApps:YES];
    [namePanel center];
    [namePanel makeKeyAndOrderFront:self];
    [nameField selectText:self];
    r = [NSApp runModalForWindow:namePanel];
    [namePanel orderOut:self];
    return r == 1 && [[nameField stringValue] length] ? [nameField stringValue] : nil;
}

- (void)newTab:(id)sender
{
    NSString *n = [self askName:@"" title:@"New Tab"];
    int t;

    if (!n) return;
    t = sh_add_tab(sh, [n cString]);
    if (t >= 0) [view selectTab:t];
}

- (void)renameTab:(id)sender
{
    NSString *n = [self askName:[NSString stringWithCString:sh->tabs[sh->current].name] title:@"Rename Tab"];

    if (n && sh_rename_tab(sh, sh->current, [n cString])) [view changed];
}

- (void)removeTab:(id)sender
{
    sh_tab *t = &sh->tabs[sh->current];

    if (sh->ntabs == 1) { NSBeep(); return; }
    if (t->nitems && NSRunAlertPanel(@"Remove Tab", @"Remove the tab \"%s\" and what is on it from the shelf?  The files themselves stay where they are.",
                                     @"Remove", @"Cancel", nil, t->name) != NSAlertDefaultReturn) return;
    sh_remove_tab(sh, sh->current);
    [view selectTab:sh->current];
}

- (void)tabLeft:(id)sender { if (sh_move_tab(sh, sh->current, sh->current - 1)) [view changed]; }
- (void)tabRight:(id)sender { if (sh_move_tab(sh, sh->current, sh->current + 1)) [view changed]; }
- (void)openSelected:(id)sender { [view openItem:[view selected]]; }

- (void)removeSelected:(id)sender
{
    if (sh_remove(sh, sh->current, [view selected])) [view changed];
    else NSBeep();
}

- (void)applyLevel
{
    [panel setLevel:sh->floating ? NSFloatingWindowLevel : NSNormalWindowLevel];
    [frontItem setTitle:sh->floating ? @"Don't Keep in Front" : @"Keep in Front"];
}

- (void)toggleFront:(id)sender
{
    sh->floating = !sh->floating;
    [self applyLevel];
    [view changed];
}

- (void)info:(id)sender
{
    NSRunAlertPanel(@"Tabbycat", @"Version %s\nA tabbed shelf for files, folders and applications, after the one in the OPENSTEP 4.0 prerelease.",
                    @"OK", nil, nil, VERSION);
}

- (id)menu:(NSMenu *)m item:(NSString *)title action:(SEL)a key:(NSString *)k
{
    id i = [m addItemWithTitle:title action:a keyEquivalent:k];

    [i setTarget:self];
    return i;
}

- (void)buildMenu
{
    NSMenu *bar = [[NSMenu alloc] initWithTitle:@"Tabbycat"], *m;

    m = [[[NSMenu alloc] initWithTitle:@"Info"] autorelease];
    [self menu:m item:@"Info Panel..." action:@selector(info:) key:@""];
    [bar setSubmenu:m forItem:[bar addItemWithTitle:@"Info" action:0 keyEquivalent:@""]];

    m = [[[NSMenu alloc] initWithTitle:@"Tab"] autorelease];
    [self menu:m item:@"New..." action:@selector(newTab:) key:@"n"];
    [self menu:m item:@"Rename..." action:@selector(renameTab:) key:@"r"];
    [self menu:m item:@"Move Left" action:@selector(tabLeft:) key:@""];
    [self menu:m item:@"Move Right" action:@selector(tabRight:) key:@""];
    [self menu:m item:@"Remove" action:@selector(removeTab:) key:@""];
    [bar setSubmenu:m forItem:[bar addItemWithTitle:@"Tab" action:0 keyEquivalent:@""]];

    m = [[[NSMenu alloc] initWithTitle:@"Item"] autorelease];
    [self menu:m item:@"Open" action:@selector(openSelected:) key:@"o"];
    [self menu:m item:@"Remove from Shelf" action:@selector(removeSelected:) key:@""];
    [bar setSubmenu:m forItem:[bar addItemWithTitle:@"Item" action:0 keyEquivalent:@""]];

    frontItem = [self menu:bar item:@"Don't Keep in Front" action:@selector(toggleFront:) key:@""];
    [bar addItemWithTitle:@"Hide" action:@selector(hide:) keyEquivalent:@"h"];
    [bar addItemWithTitle:@"Quit" action:@selector(terminate:) keyEquivalent:@"q"];
    [bar sizeToFit];
    [NSApp setMainMenu:bar];
}

- (void)start
{
    NSString *lib = [NSHomeDirectory() stringByAppendingPathComponent:@"Library"];

    mkdir([lib cString], 0755);                 /* normally there already */
    shelfFile = [[lib stringByAppendingPathComponent:@"Tabbycat.shelf"] retain];
    fonts[DR_TAB_FONT] = [[NSFont fontWithName:@"Helvetica-Bold" size:12.0] retain];
    fonts[DR_LABEL_FONT] = [[NSFont fontWithName:@"Helvetica" size:12.0] retain];
    icons = [[NSMutableDictionary alloc] init];
    stale = [[NSMutableSet alloc] init];
    opens = [[NSMutableArray alloc] init];
    sh = sh_new();
    if (!sh_open(sh, [shelfFile cString]))
        NSRunAlertPanel(@"Tabbycat", @"%@ could not be read.  It has been kept as Tabbycat.shelf.old, and the shelf starts empty.",
                        @"OK", nil, nil, shelfFile);
    panel = [[ShelfPanel alloc] initWithContentRect:NSMakeRect(0, SH_ROW_H, 400, sh_height(sh))
                                styleMask:NSBorderlessWindowMask backing:NSBackingStoreBuffered defer:NO];
    [panel setHidesOnDeactivate:NO];
    [panel setReleasedWhenClosed:NO];
    view = [[ShelfView alloc] initWithFrame:NSMakeRect(0, 0, 400, sh_height(sh))];
    [panel setContentView:view];
    [self applyLevel];
    [view resize];
    [panel orderFront:self];
    [view watch:self];
}

- (void)applicationWillTerminate:(NSNotification *)n { sh_save(sh, [shelfFile cString]); }
- (void)applicationDidFinishLaunching:(NSNotification *)n { [self start]; }

/* files may have come and gone while another application was in front */
- (void)applicationDidBecomeActive:(NSNotification *)n { [view setNeedsDisplay:YES]; }
@end

int main(int argc, char *argv[])
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

    [NSApplication sharedApplication];
    controller = [[Controller alloc] init];
    [NSApp setDelegate:controller];
    [controller buildMenu];             /* the kit shows the menu when it starts */
    [NSApp run];
    [pool release];
    return 0;
}
