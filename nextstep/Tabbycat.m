/*
 * Tabbycat.m -- the shelf on NeXTSTEP 3.3, whose Application Kit is the one before OpenStep: no NS
 * classes and no Foundation.  The OPENSTEP 4.2 version is ../openstep/Tabbycat.m; what the shelf
 * holds and where things are is in ../core/shelf.c, and the drawing in ../ui/draw.m.
 */
#import <appkit/appkit.h>
#import <dpsclient/psops.h>
#import <objc/HashTable.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <libc.h>
#include <sys/time.h>
#include "../core/shelf.h"
#include "../core/track.h"
#include "../ui/draw.h"

#define VERSION "0.3"
#define HOVER   0.6             /* seconds over a tab, while dragging, before it comes to the front */
#define WATCH   3.0             /* seconds between looks at whether the files are still there */
#define SLICE   40              /* a search for a lost one works this many milliseconds, */
#define PAUSE   0.1             /* then lets others have the machine this many seconds */

static shelf *sh;
static id fonts[2];
static HashTable *icons;        /* path -> NXImage */
static HashTable *stale;        /* paths whose icon was asked for while the file was missing */
static char shelfFile[1024];

/* A drag over the shelf is in progress.  The Workspace Manager is then waiting for our answer, and a
 * question to it (what is the icon of ...?) would leave each waiting for the other until one gives
 * up, half a minute later.  So nothing is asked before the drag is over; see -settle:. */
static BOOL dragging = NO;
static BOOL clicking = NO;      /* in -mouseDown:, which remembers an item by its place */
static char **opens;            /* application, file, application, file: for after the drag */
static int nopens;

static NXImage *icon_for(const char *path)
{
    NXImage *im = (NXImage *)[icons valueForKey:path];

    if (!im && !dragging) {
        im = [[Application workspace] getIconForFile:path];
        if (im) [icons insertKey:NXUniqueString(path) value:(void *)im];
    }
    return im;
}

/* Keeps a file for openDropped. */
static BOOL open_later(const char *app, const char *file)
{
    char **p = (char **)(opens ? realloc(opens, (nopens + 2) * sizeof(char *)) : malloc(2 * sizeof(char *)));

    if (!p) return NO;
    opens = p;
    opens[nopens++] = NXCopyStringBuffer(app);
    opens[nopens++] = NXCopyStringBuffer(file);
    return YES;
}

/* The paths being dragged, with tabs between them; free() it.  NULL if there are none. */
static char *dragged_paths(id <NXDraggingInfo> sender)
{
    Pasteboard *pb = [sender draggingPasteboard];
    char *data = NULL, *copy;
    int len = 0;

    if (![pb readType:NXFilenamePboardType data:&data length:&len] || !data) return NULL;
    copy = (char *)malloc(len + 1);
    if (copy) {
        memcpy(copy, data, len);
        copy[len] = '\0';
    }
    [pb deallocatePasteboardData:data length:len];
    return copy;
}

/* Cuts the first path off; returns the rest, or NULL after the last one. */
static char *cut(char *p)
{
    p = strchr(p, '\t');
    if (p) *p++ = '\0';
    return p;
}

static double seconds(void)
{
    struct timeval tv;

    gettimeofday(&tv, NULL);
    return tv.tv_sec + tv.tv_usec / 1000000.0;
}

/* ---- what draw.m asks for ---- */

static void use_font(int which) { [fonts[which] set]; }
static float text_width(int which, const char *text, int n) { return [fonts[which] getWidthOf:text]; }
static int file_exists(const char *path) { return access(path, 0) == 0; }

static void draw_icon(const char *path, int x, int y, int ghost)
{
    NXImage *im;
    NXPoint p;

    p.x = x;
    p.y = y;
    im = icon_for(path);
    if (!im) return;
    if (ghost) {
        if (![stale isKey:path]) [stale insertKey:NXUniqueString(path) value:(void *)1];
        [im dissolve:0.33 toPoint:&p];
        return;
    }
    if (!dragging && [stale isKey:path]) {      /* the file is back */
        [stale removeKey:path];
        [icons removeKey:path];
        [im free];
        im = icon_for(path);
    }
    [im composite:NX_SOVER toPoint:&p];
}

static dr_front front = { use_font, text_width, file_exists, draw_icon };

/* ---- a click on the shelf leaves the keyboard where it is ---- */

@interface ShelfPanel : Panel
{
}
@end

@implementation ShelfPanel
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

/* ---- the view ---- */

@interface ShelfView : View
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
    double hoverSince;
}
- (int)selected;
- changed;                      /* save, and show it */
- settle:sender;
- openDropped;
- watch:sender;
- resize;
- selectTab:(int)t;
- openItem:(int)i;
@end

@interface Controller : Object
{
    id namePanel, nameField, frontItem;
}
- newTab:sender;
- removeTab:sender;
- buildMenu;
- start;
@end

static ShelfPanel *panel;
static ShelfView *view;
static Controller *controller;

@implementation ShelfView

- initFrame:(const NXRect *)f
{
    const char *types[1];

    [super initFrame:f];
    selected = dropTab = dropSlot = dropApp = dragTab = dragItem = hoverTab = -1;
    types[0] = NXFilenamePboardType;
    [self registerForDraggedTypes:types count:1];
    [self setOpaque:YES];
    return self;
}

- (BOOL)acceptsFirstMouse { return YES; }
- (int)selected { return selected; }

- drawSelf:(const NXRect *)rects :(int)n
{
    dr_shelf(sh, &front, dropApp >= 0 ? dropApp : selected, dropTab, dropSlot);
    return self;
}

- changed
{
    static BOOL told = NO;

    if (selected >= sh->tabs[sh->current].nitems) selected = -1;
    [self display];
    sh_note(sh);
    if (!sh_save(sh, shelfFile) && !told && !dragging) {
        told = YES;             /* once is enough */
        NXRunAlertPanel("Tabbycat", "The shelf could not be saved in %s.", "OK", NULL, NULL, shelfFile);
    }
    return self;
}

/* Looks whether the files are still where they were, and for those that are not. */
- watch:sender
{
    int r, n = 0;

    if (!dragging && !over && !clicking) {
        if (!search || ++slices * PAUSE >= WATCH) {
            slices = 0;
            r = sh_watch(sh);
            if (search && (r & SH_NEW)) { sh_search_free(search); search = NULL; }
            if (!search && (r & SH_LOST)) search = sh_search_new(sh);
            if (r & SH_SAVE) [self changed];
            else if (r & SH_SEEN) [self display];
        }
        if (search && !sh_search_step(search, sh, SLICE, &n)) {
            sh_search_free(search);
            search = NULL;
            if (!n) sh_save(sh, shelfFile);     /* that it was not found */
        }
        if (n) { selected = -1; [self changed]; }
    }
    return [self perform:@selector(watch:) with:self afterDelay:(int)((search ? PAUSE : WATCH) * 1000) cancelPrevious:YES];
}

- resize
{
    const NXScreen *s = [NXApp mainScreen];
    NXRect r = s->screenBounds;

    sh->width = (int)r.size.width - SH_DOCK_W;
    sh_select_tab(sh, sh->current);             /* scrolls back if more fit now */
    r.origin.y += SH_ROW_H;
    r.size.width = sh->width;
    r.size.height = sh_height(sh);
    [panel placeWindowAndDisplay:&r];
    return self;
}

- selectTab:(int)t
{
    if (t != sh->current) selected = -1;
    if (sh_select_tab(sh, t)) [self changed];
    return self;
}

- openItem:(int)i
{
    const char *p;
    BOOL ok;

    if (i < 0 || i >= sh->tabs[sh->current].nitems) return self;
    p = sh->tabs[sh->current].items[i].path;
    if (!file_exists(p)) {                      /* look for it once more */
        sh_retry(sh);
        NXBeep();
        return self;
    }
    if (sh_is_app(p)) ok = [[Application workspace] launchApplication:p];
    else ok = [[Application workspace] openFile:p];
    if (!ok) NXBeep();
    else [NXApp deactivateSelf];                /* the other application's turn */
    return self;
}

/* ---- dragging from the shelf ---- */

- dragItem:(int)i event:(NXEvent *)down from:(NXPoint *)start to:(NXPoint *)now
{
    Pasteboard *pb = [Pasteboard newName:NXDragPboard];
    const char *path = sh->tabs[sh->current].items[i].path;
    const char *types[1];
    NXImage *im = icon_for(path);
    NXPoint at, offset;
    sh_rect r;

    if (!im) return self;
    sh_item_rect(sh, i, &r);
    dragTab = sh->current;
    dragItem = i;
    types[0] = NXFilenamePboardType;
    [pb declareTypes:types num:1 owner:nil];
    [pb writeType:NXFilenamePboardType data:path length:strlen(path) + 1];
    at.x = r.x + (r.w - SH_ICON) / 2;
    at.y = SH_ICON_Y;
    offset.x = now->x - start->x;
    offset.y = now->y - start->y;
    dragging = YES;
    [self dragImage:im at:&at offset:&offset event:down pasteboard:pb source:self slideBack:NO];
    dragItem = dragTab = -1;
    return [self perform:@selector(settle:) with:self afterDelay:500 cancelPrevious:YES];
}

- (NXDragOperation)draggingSourceOperationMaskForLocal:(BOOL)local { return NX_DragOperationAll; }

/* Dropped where nothing takes it: gone from the shelf, as from the Dock.  The file is not touched. */
- draggedImage:(NXImage *)image endedAt:(NXPoint *)p deposited:(BOOL)taken
{
    int t = dragTab, i = dragItem;
    NXRect f;

    dragTab = dragItem = -1;
    [panel getFrame:&f];
    if (taken || t < 0 || NXPointInRect(p, &f)) return self;
    sh_remove(sh, t, i);
    selected = -1;
    return [self changed];
}

/* ---- dragging to the shelf ---- */

- (NXDragOperation)track:(id <NXDraggingInfo>)sender
{
    NXPoint p = [sender draggingLocation];
    int mask = [sender draggingSourceOperationMask];
    const char *types[1];
    double now = seconds();
    int i, tab = -1, slot = -1, app = -1;

    types[0] = NXFilenamePboardType;
    if (![[sender draggingPasteboard] findAvailableTypeFrom:types num:1]) return NX_DragOperationNone;
    [self convertPoint:&p fromView:nil];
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
    if (mask & NX_DragOperationGeneric) return NX_DragOperationGeneric;
    if (mask & NX_DragOperationLink) return NX_DragOperationLink;
    if (mask & NX_DragOperationCopy) return NX_DragOperationCopy;
    return NX_DragOperationNone;
}

/* after the drag: the Workspace Manager may be asked again */
- settle:sender
{
    if (over) return self;                      /* the next drag is here already: it settles too */
    dragging = NO;
    [self changed];
    return [self openDropped];
}

- openDropped
{
    char **todo = opens;
    int n = nopens, k;
    BOOL some = NO, all = YES;

    opens = NULL;
    nopens = 0;
    if (!n) return self;
    [NXApp activateSelf:YES];                   /* only the active application can give its turn away */
    for (k = 0; k < n; k += 2) {
        if ([[Application workspace] openFile:todo[k + 1] withApplication:todo[k]]) some = YES;
        else all = NO;
        free(todo[k]);
        free(todo[k + 1]);
    }
    free(todo);
    if (!all) NXBeep();
    if (some) [NXApp deactivateSelf];
    return self;
}

- endTracking
{
    over = NO;
    dropTab = dropSlot = dropApp = hoverTab = -1;
    return [self display];
}

- (NXDragOperation)draggingEntered:(id <NXDraggingInfo>)sender
{
    char *all = dragged_paths(sender), *p, *next;

    dragging = over = YES;
    carriesApp = NO;
    for (p = all; p && *p; p = next) {
        next = cut(p);
        if (sh_is_app(p)) carriesApp = YES;
    }
    if (all) free(all);
    hoverTab = -1;
    return [self track:sender];
}

- (NXDragOperation)draggingUpdated:(id <NXDraggingInfo>)sender { return [self track:sender]; }

- draggingExited:(id <NXDraggingInfo>)sender
{
    [self endTracking];
    if (dragItem < 0) [self perform:@selector(settle:) with:self afterDelay:100 cancelPrevious:YES];
    return self;                                /* else the drag is ours, and goes on */
}

- (BOOL)prepareForDragOperation:(id <NXDraggingInfo>)sender { return YES; }

- (BOOL)performDragOperation:(id <NXDraggingInfo>)sender
{
    int t = dropTab >= 0 ? dropTab : sh->current;
    int at = dropTab >= 0 ? -1 : dropSlot;
    char *all, *p, *next;
    BOOL ok = NO;

    if (dropApp < 0 && [sender draggingSource] == self && dragItem >= 0) {
        ok = sh_move(sh, dragTab, dragItem, t, at);
    } else if ((all = dragged_paths(sender)) != NULL) {
        for (p = all; p && *p; p = next) {
            next = cut(p);
            if (dropApp >= 0) {                 /* the shelf stays as it is */
                if (open_later(sh->tabs[sh->current].items[dropApp].path, p)) ok = YES;
            } else if (sh_put(sh, t, p, at)) {
                ok = YES;
                if (at >= 0) at = sh_find(sh, t, p) + 1;
            }
        }
        free(all);
    }
    selected = -1;
    [self endTracking];
    if (dragItem < 0) [self perform:@selector(settle:) with:self afterDelay:100 cancelPrevious:YES];
    return ok;                                  /* our own drag settles when it returns */
}

- concludeDragOperation:(id <NXDraggingInfo>)sender { return self; }

/* ---- the mouse ---- */

- mouseDown:(NXEvent *)e
{
    NXEvent down = *e, *n;      /* the kit reuses its event */
    NXPoint start = e->location, p;
    int i, mask;

    [self convertPoint:&start fromView:nil];
    switch (sh_hit(sh, (int)start.x, (int)start.y, &i)) {
    case SH_PLUS:
        [controller newTab:self];
        break;
    case SH_TAB:                /* the front tab folds the shelf up and down */
        if (sh->collapsed || i == sh->current) {
            sh->collapsed = !sh->collapsed;
            [self resize];
        }
        [self selectTab:i];
        break;
    case SH_LEFT:
        sh_scroll(sh, -(sh_visible(sh) - 1));
        [self display];
        break;
    case SH_RIGHT:
        sh_scroll(sh, sh_visible(sh) - 1);
        [self display];
        break;
    case SH_ITEM:
        selected = i;
        [self display];
        if (down.data.mouse.click >= 2) { [self openItem:i]; break; }
        mask = [window addToEventMask:NX_LMOUSEDRAGGEDMASK];
        clicking = YES;
        for (;;) {
            n = [NXApp getNextEvent:(NX_LMOUSEDRAGGEDMASK | NX_LMOUSEUPMASK)];
            if (n->type == NX_LMOUSEUP) break;
            p = n->location;
            [self convertPoint:&p fromView:nil];
            if (p.x - start.x > 4 || start.x - p.x > 4 || p.y - start.y > 4 || start.y - p.y > 4) {
                [self dragItem:i event:&down from:&start to:&p];
                break;
            }
        }
        clicking = NO;
        [window setEventMask:mask];
        break;
    default:
        selected = -1;
        [self display];
    }
    return self;
}
@end

/* ---- menus and panels ---- */

@implementation Controller

- button:(const char *)title x:(float)x action:(SEL)a
{
    NXRect r;
    id b;

    NXSetRect(&r, x, 12.0, 74.0, 26.0);
    b = [[Button alloc] initFrame:&r title:title tag:0 target:self action:a key:0 enabled:YES];
    [[namePanel contentView] addSubview:b];
    return b;
}

- buildNamePanel
{
    NXRect r;
    id l;

    NXSetRect(&r, 0.0, 0.0, 300.0, 96.0);
    namePanel = [[Panel alloc] initContent:&r style:NX_TITLEDSTYLE backing:NX_BUFFERED buttonMask:0 defer:YES];
    [namePanel setFreeWhenClosed:NO];
    NXSetRect(&r, 10.0, 60.0, 50.0, 18.0);
    l = [[TextField alloc] initFrame:&r];
    [l setStringValue:"Name:"];
    [l setEditable:NO];
    [l setSelectable:NO];
    [l setBezeled:NO];
    [l setBackgroundTransparent:YES];
    [[namePanel contentView] addSubview:l];
    NXSetRect(&r, 62.0, 57.0, 228.0, 22.0);
    nameField = [[TextField alloc] initFrame:&r];
    [nameField setEditable:YES];
    [nameField setBezeled:YES];
    [nameField setTarget:self];
    [nameField setAction:@selector(nameOK:)];
    [[namePanel contentView] addSubview:nameField];
    [self button:"Cancel" x:136.0 action:@selector(nameCancel:)];
    [self button:"OK" x:216.0 action:@selector(nameOK:)];
    return self;
}

- nameOK:sender { [NXApp stopModal:1]; return self; }
- nameCancel:sender { [NXApp stopModal:0]; return self; }

/* NULL if cancelled or empty */
- (const char *)askName:(const char *)old title:(const char *)title
{
    int r;

    if (!namePanel) [self buildNamePanel];
    [namePanel setTitle:title];
    [nameField setStringValue:old];
    [NXApp activateSelf:YES];
    [namePanel center];
    [namePanel makeKeyAndOrderFront:self];
    [nameField selectText:self];
    r = [NXApp runModalFor:namePanel];
    [namePanel orderOut:self];
    return r == 1 && *[nameField stringValue] ? [nameField stringValue] : NULL;
}

- newTab:sender
{
    const char *n = [self askName:"" title:"New Tab"];
    int t;

    if (!n) return self;
    t = sh_add_tab(sh, n);
    if (t >= 0) [view selectTab:t];
    return self;
}

- renameTab:sender
{
    const char *n = [self askName:sh->tabs[sh->current].name title:"Rename Tab"];

    if (n && sh_rename_tab(sh, sh->current, n)) [view changed];
    return self;
}

- removeTab:sender
{
    sh_tab *t = &sh->tabs[sh->current];

    if (sh->ntabs == 1) { NXBeep(); return self; }
    if (t->nitems && NXRunAlertPanel("Remove Tab", "Remove the tab \"%s\" and what is on it from the shelf?  The files themselves stay where they are.",
                                     "Remove", "Cancel", NULL, t->name) != NX_ALERTDEFAULT) return self;
    sh_remove_tab(sh, sh->current);
    [view selectTab:sh->current];
    return self;
}

- tabLeft:sender { if (sh_move_tab(sh, sh->current, sh->current - 1)) [view changed]; return self; }
- tabRight:sender { if (sh_move_tab(sh, sh->current, sh->current + 1)) [view changed]; return self; }
- openSelected:sender { [view openItem:[view selected]]; return self; }

- removeSelected:sender
{
    if (sh_remove(sh, sh->current, [view selected])) [view changed];
    else NXBeep();
    return self;
}

- applyLevel
{
    [panel setFloatingPanel:sh->floating ? YES : NO];
    [frontItem setTitle:sh->floating ? "Don't Keep in Front" : "Keep in Front"];
    return self;
}

- toggleFront:sender
{
    sh->floating = !sh->floating;
    [self applyLevel];
    [view changed];
    return self;
}

- info:sender
{
    NXRunAlertPanel("Tabbycat", "Version %s\nA tabbed shelf for files, folders and applications, after the one in the OPENSTEP 4.0 prerelease.",
                    "OK", NULL, NULL, VERSION);
    return self;
}

- menu:(Menu *)m item:(const char *)title action:(SEL)a key:(int)k
{
    id i = [m addItem:title action:a keyEquivalent:(unsigned short)k];

    [i setTarget:self];
    return i;
}

- buildMenu
{
    Menu *bar = [[Menu alloc] initTitle:"Tabbycat"], *m;

    m = [[Menu alloc] initTitle:"Info"];
    [self menu:m item:"Info Panel..." action:@selector(info:) key:0];
    [m sizeToFit];
    [bar setSubmenu:m forItem:[bar addItem:"Info" action:(SEL)0 keyEquivalent:0]];

    m = [[Menu alloc] initTitle:"Tab"];
    [self menu:m item:"New..." action:@selector(newTab:) key:'n'];
    [self menu:m item:"Rename..." action:@selector(renameTab:) key:'r'];
    [self menu:m item:"Move Left" action:@selector(tabLeft:) key:0];
    [self menu:m item:"Move Right" action:@selector(tabRight:) key:0];
    [self menu:m item:"Remove" action:@selector(removeTab:) key:0];
    [m sizeToFit];
    [bar setSubmenu:m forItem:[bar addItem:"Tab" action:(SEL)0 keyEquivalent:0]];

    m = [[Menu alloc] initTitle:"Item"];
    [self menu:m item:"Open" action:@selector(openSelected:) key:'o'];
    [self menu:m item:"Remove from Shelf" action:@selector(removeSelected:) key:0];
    [m sizeToFit];
    [bar setSubmenu:m forItem:[bar addItem:"Item" action:(SEL)0 keyEquivalent:0]];

    frontItem = [self menu:bar item:"Don't Keep in Front" action:@selector(toggleFront:) key:0];
    [[bar addItem:"Hide" action:@selector(hide:) keyEquivalent:'h'] setTarget:NXApp];
    [[bar addItem:"Quit" action:@selector(terminate:) keyEquivalent:'q'] setTarget:NXApp];
    [bar sizeToFit];
    [NXApp setMainMenu:bar];
    return self;
}

- start
{
    NXRect r;

    sprintf(shelfFile, "%.900s/Library", NXHomeDirectory());
    mkdir(shelfFile, 0755);                     /* normally there already */
    strcat(shelfFile, "/Tabbycat.shelf");
    fonts[DR_TAB_FONT] = [Font newFont:"Helvetica-Bold" size:12.0 matrix:NX_IDENTITYMATRIX];
    fonts[DR_LABEL_FONT] = [Font newFont:"Helvetica" size:12.0 matrix:NX_IDENTITYMATRIX];
    icons = [[HashTable alloc] initKeyDesc:"*" valueDesc:"!"];
    stale = [[HashTable alloc] initKeyDesc:"*" valueDesc:"!"];
    sh = sh_new();
    if (!sh_open(sh, shelfFile))
        NXRunAlertPanel("Tabbycat", "%s could not be read.  It has been kept as Tabbycat.shelf.old, and the shelf starts empty.",
                        "OK", NULL, NULL, shelfFile);
    NXSetRect(&r, 0.0, (float)SH_ROW_H, 400.0, (float)sh_height(sh));
    panel = [[ShelfPanel alloc] initContent:&r style:NX_PLAINSTYLE backing:NX_BUFFERED buttonMask:0 defer:NO];
    [panel setHideOnDeactivate:NO];
    [panel setFreeWhenClosed:NO];
    r.origin.x = r.origin.y = 0.0;
    view = [[ShelfView alloc] initFrame:&r];
    [[panel setContentView:view] free];
    [self applyLevel];
    [view resize];
    [panel display];            /* a new window does not let its views draw before this */
    [panel orderFront:self];
    [view watch:self];
    return self;
}

- appWillTerminate:sender { sh_save(sh, shelfFile); return self; }
- appDidInit:sender { return [self start]; }

/* files may have come and gone while another application was in front */
- appDidBecomeActive:sender { [view display]; return self; }
@end

int main(int argc, char *argv[])
{
    [Application new];
    controller = [[Controller alloc] init];
    [NXApp setDelegate:controller];
    [controller buildMenu];             /* the kit shows the menu when it starts */
    [NXApp run];
    [NXApp free];
    return 0;
}
