/*
 * Tabbycat.m -- the shelf on OPENSTEP 4.2.  The NeXTSTEP 3.3 version is ../nextstep/Tabbycat.m; what
 * the shelf holds and where things are is in ../core/shelf.c, and the drawing in ../ui/draw.m.
 */
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <AppKit/psops.h>
#import <AppKit/psopsNeXT.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <libc.h>
#include <sys/types.h>
#include <sys/stat.h>
#include "../core/shelf.h"
#include "../core/track.h"
#include "../core/launch.h"
#include "../ui/draw.h"

#define VERSION "0.7.1"
#define HOVER   0.6             /* seconds over a tab, while dragging, before it comes to the front */
#define WATCH   3.0             /* seconds between looks at whether the files are still there */
#define SLICE   40              /* a search for a lost one works this many milliseconds, */
#define PAUSE   0.1             /* then lets others have the machine this many seconds */
#define PEEK    0.1             /* seconds between looks at the pointer, when hiding */
#define LINGER  0.7             /* seconds the shelf stays after the pointer has left */
#define STEPS   6               /* of the slide in and out */
#define TURN    0.2             /* seconds for becoming the active application to take effect */

extern int access(const char *path, int mode);
extern int mkdir(const char *path, int mode);

static shelf *sh;
static char *program;                   /* this one's path */
static NSFont *fonts[2];
static NSMutableDictionary *icons;      /* path -> NSImage */
static NSMutableSet *stale;             /* paths whose icon was asked for while the file was missing */

/* A drag over the shelf is in progress.  The Workspace Manager is then waiting for our answer, and a
 * question to it (what is the icon of ...?) would leave each waiting for the other until one gives
 * up, half a minute later.  So nothing is asked before the drag is over; see -settle:. */
static BOOL dragging = NO;
static BOOL clicking = NO;              /* in -mouseDown:, which remembers an item by its place */
static BOOL away = NO;                  /* hidden at the edge now */
static NSTimeInterval leave;            /* when to hide, if the pointer does not come back */
static NSMutableSet *folders;           /* paths that are folders to the user: not .app, .rtfd and the like */
static NSMutableArray *later;           /* what to do, with what, a file; again and again: for after the drag */
#define OPEN @"open"                    /* or one of the Workspace Manager's operations */

/* An icon is as large as whoever made it liked, and the Workspace Manager hands it over like that. */
static void fit(NSImage *im)
{
    NSSize z = [im size];
    float most = z.width > z.height ? z.width : z.height;

    if (most <= SH_ICON) return;
    [im setScalesWhenResized:YES];
    [im setSize:NSMakeSize(z.width * SH_ICON / most, z.height * SH_ICON / most)];
}

static NSImage *icon_for(NSString *path)
{
    NSImage *im = [icons objectForKey:path];
    NSString *app = nil, *type = nil;

    if (!im && !dragging) {
        im = [[NSWorkspace sharedWorkspace] iconForFile:path];
        if (im) {
            fit(im);
            [icons setObject:im forKey:path];
        }
        [folders removeObject:path];
        if ([[NSWorkspace sharedWorkspace] getInfoForFile:path application:&app type:&type] &&
            ([type isEqualToString:NSDirectoryFileType] || [type isEqualToString:NSFilesystemFileType]))
            [folders addObject:path];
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
    int dropOn;                 /* or the application or folder that would get it, or -1 */
    NSString *verb;             /* and what would be done then */
    NSArray *carried;           /* the paths in the drag */
    BOOL over;                  /* a drag is over the shelf now */
    BOOL carriesApp;            /* and there is an application in it, */
    BOOL rearranging;           /* or an application or folder from the shelf itself */
    sh_search *search;          /* for files that have been moved, or NULL */
    int slices;                 /* of it since the last look at the others */
    int dragTab, dragItem;      /* the item being dragged from here, or -1 */
    int hoverTab;
    NSTimeInterval hoverSince;
}
- (int)selected;
- (void)changed;                /* save, and show it */
- (void)settleSoon:(NSTimeInterval)delay;
- (void)doLater;
- (void)watch:(id)sender;
- (void)peek:(id)sender;
- (void)comeFor:(NSTimeInterval)seconds;
- (void)resize;
- (void)selectTab:(int)t;
- (void)openItem:(int)i;
- (void)open:(NSArray *)files with:(NSString *)app;
@end

@interface Controller : NSObject
{
    NSPanel *namePanel;
    NSTextField *nameField;
    id frontItem, hideItem;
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
    selected = dropTab = dropSlot = dropOn = dragTab = dragItem = hoverTab = -1;
    [self registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
    return self;
}

- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (int)selected { return selected; }

- (void)drawRect:(NSRect)r { dr_shelf(sh, &front, dropOn >= 0 ? dropOn : selected, dropTab, dropSlot); }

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
    int r, t, i, n = 0;

    if (la_failed()) NSBeep();                  /* something could not be opened */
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
        /* during a drag it is too late to ask for what is on the other tabs */
        for (t = 0; t < sh->ntabs; t++)
            for (i = 0; i < sh->tabs[t].nitems; i++)
                if (file_exists(sh->tabs[t].items[i].path)) icon_for([NSString stringWithCString:sh->tabs[t].items[i].path]);
    }
    [self performSelector:@selector(watch:) withObject:nil afterDelay:search ? PAUSE : WATCH];
}

/* not +mainScreen: that is where the key window is */
static int screens(sh_rect *r)
{
    NSArray *a = [NSScreen screens];
    int i, n = [a count];

    if (n > SH_SCREENS) n = SH_SCREENS;
    for (i = 0; i < n; i++) {
        NSRect f = [[a objectAtIndex:i] frame];

        r[i].x = (int)f.origin.x; r[i].y = (int)f.origin.y;
        r[i].w = (int)f.size.width; r[i].h = (int)f.size.height;
    }
    return n;
}

- (void)resize
{
    sh_rect all[SH_SCREENS], r;

    r = sh_place(sh, all, screens(all));
    [panel setFrame:NSMakeRect(r.x, r.y, r.w, r.h) display:YES];
}

/* ---- hiding at the edge ---- */

- (void)slide:(BOOL)coming
{
    NSRect f = [panel frame];
    int k, way = sh->row + (int)f.size.height;

    if (coming) {
        [self display];
        if (!sh->under) [panel setFrameOrigin:NSMakePoint(f.origin.x, sh->base - f.size.height)];
        [panel orderFrontRegardless];
    }
    for (k = 1; k <= STEPS && !sh->under; k++) {
        [panel setFrameOrigin:NSMakePoint(f.origin.x, sh->base + sh->row - way * (coming ? STEPS - k : k) / STEPS)];
        PSWait();
        usleep(12000);
    }
    if (!coming) [panel orderOut:self];
    away = !coming;
}

/* shows the shelf at least this long */
- (void)comeFor:(NSTimeInterval)seconds
{
    leave = [NSDate timeIntervalSinceReferenceDate] + seconds;
    if (away && ![NSApp isHidden]) [self slide:YES];
}

/* The kit reports the pointer only over our own windows, and there is none when the shelf is away. */
- (void)peek:(id)sender
{
    float x, y;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];

    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(peek:) object:nil];
    if (!sh->hiding) { [self comeFor:0]; return; }
    if (![NSApp isHidden]) {
        PScurrentmouse(0, &x, &y);              /* 0: in the coordinates of the screen */
        if (dragItem >= 0 || clicking || sh_wanted(sh, (int)(x - [panel frame].origin.x), (int)y - sh->base, away)) {
            if (away) [self slide:YES];
            if (leave < now + LINGER) leave = now + LINGER;
        } else if (!away && now > leave) [self slide:NO];
    }
    [self performSelector:@selector(peek:) withObject:nil afterDelay:PEEK];
}

- (void)selectTab:(int)t
{
    if (t != sh->current) selected = -1;
    if (sh_select_tab(sh, t)) [self changed];
}

- (void)openItem:(int)i
{
    NSString *p;

    if (i < 0 || i >= sh->tabs[sh->current].nitems) return;
    p = [NSString stringWithCString:sh->tabs[sh->current].items[i].path];
    if (!file_exists([p cString])) {            /* look for it once more */
        sh_retry(sh);
        NSBeep();
        return;
    }
    [self open:[NSArray arrayWithObject:p] with:nil];
}

/* An application that starts comes to the front only if no other is active then, and only the active
 * one can give its turn away.  So: take the turn, give it away, and have the files opened. */
- (void)open:(NSArray *)files with:(NSString *)app
{
    if (![NSApp isActive]) [NSApp activateIgnoringOtherApps:YES];
    [self performSelector:@selector(launch:) withObject:[NSArray arrayWithObjects:files, app, nil] afterDelay:TURN];
}

- (void)launch:(NSArray *)what
{
    NSArray *files = [what objectAtIndex:0];
    char *app = [what count] > 1 ? (char *)[[what objectAtIndex:1] cString] : NULL;
    int i, n = [files count];
    char **names = (char **)malloc((n + 1) * sizeof(char *));

    if (!names) return;
    for (i = 0; i < n; i++) names[i] = (char *)[[files objectAtIndex:i] cString];
    [NSApp deactivate];
    if (!la_open(program, app, names, n)) NSBeep();
    free(names);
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

/* What dropping the files on item i would do to them, or nil. */
- (NSString *)verbFor:(int)i mask:(unsigned int)mask
{
    const char *c = sh->tabs[sh->current].items[i].path;
    unsigned k;

    if (rearranging || !file_exists(c) || ![carried count]) return nil;
    if (sh_is_app(c)) return carriesApp ? nil : OPEN;   /* applications do not open each other */
    if (![folders containsObject:[NSString stringWithCString:c]] || access(c, 2) != 0) return nil;
    for (k = 0; k < [carried count]; k++)
        if (!sh_fits([[carried objectAtIndex:k] cString], c)) return nil;
    /* the mask says which of Command, Alternate and Control are down, if any */
    if (mask & NSDragOperationGeneric) {
        if ((mask & NSDragOperationCopy) && !sh_same_disk([[carried objectAtIndex:0] cString], c))
            return NSWorkspaceCopyOperation;
        return NSWorkspaceMoveOperation;
    }
    if (mask & NSDragOperationCopy) return NSWorkspaceCopyOperation;
    if (mask & NSDragOperationLink) return NSWorkspaceLinkOperation;
    return nil;
}

- (unsigned int)track:(id <NSDraggingInfo>)sender
{
    NSPoint p = [self convertPoint:[sender draggingLocation] fromView:nil];
    unsigned int mask = [sender draggingSourceOperationMask];
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    int i, tab = -1, slot = -1, on = -1;

    verb = nil;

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
            on = sh_drop_on(sh, (int)p.x, (int)p.y);
            if (on >= 0) verb = [self verbFor:on mask:mask];
            if (!verb) on = -1;
            if (on < 0) slot = sh_drop_slot(sh, (int)p.x);
        }
    }
    if (tab != dropTab || slot != dropSlot || on != dropOn) {
        dropOn = on;
        dropTab = tab;
        dropSlot = slot;
        [self display];
    }
    if (verb == NSWorkspaceMoveOperation) return NSDragOperationGeneric;
    if (verb == NSWorkspaceCopyOperation) return NSDragOperationCopy;
    if (verb == NSWorkspaceLinkOperation) return NSDragOperationLink;
    /* else the file itself stays where it is, whatever the cursor says */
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
    [self doLater];
}

- (void)doLater
{
    NSArray *todo = [later autorelease];
    NSWorkspace *ws = [NSWorkspace sharedWorkspace];
    BOOL all = YES;
    unsigned k, n = [todo count], clashes = 0;
    NSString *clash = nil;

    later = [[NSMutableArray alloc] init];
    for (k = 0; k + 2 < n; k += 3) {
        NSString *what = [todo objectAtIndex:k], *with = [todo objectAtIndex:k + 1], *file = [todo objectAtIndex:k + 2];

        if ([what isEqualToString:OPEN]) {
            NSMutableArray *files = [NSMutableArray arrayWithObject:file];

            /* together, or the application might be started twice */
            for (; k + 5 < n && [[todo objectAtIndex:k + 3] isEqualToString:OPEN] && [[todo objectAtIndex:k + 4] isEqualToString:with]; k += 3)
                [files addObject:[todo objectAtIndex:k + 5]];
            [self open:files with:with];
        } else {
            NSString *dir = [file stringByDeletingLastPathComponent];
            NSMutableArray *names = [NSMutableArray array];
            int tag = 0;

            /* Files from one folder are one operation.  It would do nothing at all, and not say why,
             * if there was something with the name of one of them. */
            for (;; k += 3) {
                file = [todo objectAtIndex:k + 2];
                if (!sh_clashes([file cString], [with cString])) [names addObject:[file lastPathComponent]];
                else if (!clashes++) clash = [NSString stringWithFormat:@"\"%@\" already has something called \"%@\"",
                                                       [with lastPathComponent], [file lastPathComponent]];
                if (!(k + 5 < n && [[todo objectAtIndex:k + 3] isEqualToString:what] && [[todo objectAtIndex:k + 4] isEqualToString:with]
                   && [[[todo objectAtIndex:k + 5] stringByDeletingLastPathComponent] isEqualToString:dir])) break;
            }
            if ([names count] && (![ws performFileOperation:what source:dir destination:with files:names tag:&tag] || tag < 0)) all = NO;
        }
    }
    if (clashes) {
        [NSApp activateIgnoringOtherApps:YES];
        if (clashes == 1) NSRunAlertPanel(@"Tabbycat", @"%@.  The file has been left where it was.", @"OK", nil, nil, clash);
        else NSRunAlertPanel(@"Tabbycat", @"%@, and so on for %d files.  They have been left where they were.", @"OK", nil, nil, clash, (int)clashes);
    } else if (!all) NSBeep();
}

- (void)settleSoon:(NSTimeInterval)delay
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(settle:) object:nil];
    [self performSelector:@selector(settle:) withObject:nil afterDelay:delay];
}

- (void)endTracking
{
    over = NO;
    dropTab = dropSlot = dropOn = hoverTab = -1;
    [self setNeedsDisplay:YES];
}

- (unsigned int)draggingEntered:(id <NSDraggingInfo>)sender
{
    BOOL ours = [sender draggingSource] == self;
    unsigned k;

    [carried release];
    carried = [[[sender draggingPasteboard] propertyListForType:NSFilenamesPboardType] retain];
    dragging = over = YES;
    carriesApp = rearranging = NO;
    for (k = 0; k < [carried count]; k++) {
        if (sh_is_app([[carried objectAtIndex:k] cString])) carriesApp = YES;
        if (ours && (carriesApp || [folders containsObject:[carried objectAtIndex:k]])) rearranging = YES;
    }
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
    int t = dropTab >= 0 ? dropTab : sh->current;
    int at = dropTab >= 0 ? -1 : dropSlot;
    BOOL ok = NO;
    unsigned k;

    if (dropOn >= 0) {                          /* the shelf stays as it is */
        NSString *with = [NSString stringWithCString:sh->tabs[sh->current].items[dropOn].path];

        for (k = 0; k < [carried count]; k++) {
            [later addObject:verb];
            [later addObject:with];
            [later addObject:[carried objectAtIndex:k]];
            ok = YES;
        }
    } else if ([sender draggingSource] == self && dragItem >= 0) {
        ok = sh_move(sh, dragTab, dragItem, t, at);
    } else {
        for (k = 0; k < [carried count]; k++) {
            const char *c = [[carried objectAtIndex:k] cString];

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
            [self comeFor:2.0];         /* folded, it is no longer under the pointer */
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

- (void)nameHiding { [hideItem setTitle:sh->hiding ? @"Don't Hide at Edge" : @"Hide at Edge"]; }

- (void)toggleHiding:(id)sender
{
    sh->hiding = !sh->hiding;
    [self nameHiding];
    [view changed];
    [view comeFor:1.5];
    [view peek:self];
}

- (void)nextScreen:(id)sender
{
    sh_rect all[SH_SCREENS];

    sh_next_screen(sh, screens(all));
    [view changed];
    [view resize];
    [view comeFor:2.0];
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
    sh_rect all[SH_SCREENS];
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
    hideItem = [self menu:bar item:@"Don't Hide at Edge" action:@selector(toggleHiding:) key:@""];
    if (screens(all) > 1) [self menu:bar item:@"Next Screen" action:@selector(nextScreen:) key:@""];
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
    folders = [[NSMutableSet alloc] init];
    later = [[NSMutableArray alloc] init];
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
    [self nameHiding];
    [view watch:self];
    [view comeFor:2.0];                 /* so that one sees where it goes */
    [view peek:self];
}

- (void)applicationWillTerminate:(NSNotification *)n { sh_save(sh, [shelfFile cString]); }
- (void)applicationDidFinishLaunching:(NSNotification *)n { [self start]; }

/* files may have come and gone while another application was in front */
- (void)applicationDidBecomeActive:(NSNotification *)n
{
    [view setNeedsDisplay:YES];
    [view comeFor:2.0];                 /* the menu is about what is on it */
}
@end

/* The second process of launch.h: asks for these to be opened, waits, and says whether they were. */
static int open_all(const char *app, char **files, int n)
{
    NSWorkspace *ws = [NSWorkspace sharedWorkspace];
    int i, bad = 0;

    for (i = 0; i < n; i++) {
        NSString *file = [NSString stringWithCString:files[i]];

        if (strcmp(app, "-") ? ![ws openFile:file withApplication:[NSString stringWithCString:app]]
            : sh_is_app(files[i]) ? ![ws launchApplication:file] : ![ws openFile:file]) bad = 1;
    }
    return bad;
}

int main(int argc, char *argv[])
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

    program = argv[0];
    if (argc > 3 && !strcmp(argv[1], LA_FLAG)) return open_all(argv[2], argv + 3, argc - 3);
    [NSApplication sharedApplication];
    controller = [[Controller alloc] init];
    [NSApp setDelegate:controller];
    [controller buildMenu];             /* the kit shows the menu when it starts */
    [NSApp run];
    [pool release];
    return 0;
}
