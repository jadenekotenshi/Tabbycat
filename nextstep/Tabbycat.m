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

static shelf *sh;
static char *program;           /* this one's path */
static id fonts[2];
static HashTable *icons;        /* path -> NXImage */
static HashTable *stale;        /* paths whose icon was asked for while the file was missing */
static char shelfFile[1024];

/* A drag over the shelf is in progress.  The Workspace Manager is then waiting for our answer, and a
 * question to it (what is the icon of ...?) would leave each waiting for the other until one gives
 * up, half a minute later.  So nothing is asked before the drag is over; see -settle:. */
static BOOL dragging = NO;
static BOOL clicking = NO;      /* in -mouseDown:, which remembers an item by its place */
static BOOL away = NO;          /* hidden at the edge now */
static double leave;            /* when to hide, if the pointer does not come back */
static HashTable *folders;      /* paths that are folders to the user: not .app, .rtfd and the like */
typedef struct { const char *what; char *with, *file; } job;
typedef struct { char *app, **files; int n; } start;    /* what to open, once it is not our turn */
static job *later;              /* for after the drag */
static int nlater;
#define OPEN "open"             /* or one of the Workspace Manager's operations */

/* An icon is as large as whoever made it liked, and the Workspace Manager hands it over like that. */
static void fit(NXImage *im)
{
    NXSize z;
    float most;

    [im getSize:&z];
    most = z.width > z.height ? z.width : z.height;
    if (most <= SH_ICON) return;
    z.width *= SH_ICON / most;
    z.height *= SH_ICON / most;
    [im setScalable:YES];
    [im setSize:&z];
}

static NXImage *icon_for(const char *path)
{
    NXImage *im = (NXImage *)[icons valueForKey:path];
    char *app = NULL;
    NXAtom type = NULL;

    if (!im && !dragging) {
        im = [[Application workspace] getIconForFile:path];
        if (im) {
            fit(im);
            [icons insertKey:NXUniqueString(path) value:(void *)im];
        }
        [folders removeKey:path];
        if ([[Application workspace] getInfoForFile:path application:&app type:&type] && type &&
            (!strcmp(type, NXDirectoryFileType) || !strcmp(type, NXFilesystemFileType)))
            [folders insertKey:NXUniqueString(path) value:(void *)1];
    }
    return im;
}

/* Keeps something for -doLater. */
static BOOL do_later(const char *what, const char *with, const char *file)
{
    job *p = (job *)(later ? realloc(later, (nlater + 1) * sizeof(job)) : malloc(sizeof(job)));

    if (!p) return NO;
    later = p;
    later[nlater].what = what;
    later[nlater].with = NXCopyStringBuffer(with);
    later[nlater].file = NXCopyStringBuffer(file);
    nlater++;
    return YES;
}

/* The paths being dragged, one after the other, and an empty one; free() it.  NULL if there are none. */
static char *dragged_paths(id <NXDraggingInfo> sender)
{
    Pasteboard *pb = [sender draggingPasteboard];
    char *data = NULL, *copy;
    int len = 0, i;

    if (![pb readType:NXFilenamePboardType data:&data length:&len] || !data) return NULL;
    copy = (char *)malloc(len + 2);
    if (copy) {
        for (i = 0; i < len; i++) copy[i] = data[i] == '\t' ? '\0' : data[i];
        copy[len] = copy[len + 1] = '\0';
    }
    [pb deallocatePasteboardData:data length:len];
    return copy;
}

/* The length of the folder part of a path, with its last "/". */
static int dir_length(const char *path) { return strrchr(path, '/') - path + 1; }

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
    int dropOn;                 /* or the application or folder that would get it, or -1 */
    const char *verb;           /* and what would be done then */
    char *carried;              /* the paths in the drag, see dragged_paths */
    BOOL over;                  /* a drag is over the shelf now */
    BOOL carriesApp;            /* and there is an application in it, */
    BOOL rearranging;           /* or an application or folder from the shelf itself */
    sh_search *search;          /* for files that have been moved, or NULL */
    int slices;                 /* of it since the last look at the others */
    int dragTab, dragItem;      /* the item being dragged from here, or -1 */
    int hoverTab;
    double hoverSince;
}
- (int)selected;
- changed;                      /* save, and show it */
- settle:sender;
- doLater;
- watch:sender;
- peek:sender;
- comeFor:(double)delay;
- resize;
- selectTab:(int)t;
- openItem:(int)i;
- open:(char **)files count:(int)n with:(const char *)app;
@end

@interface Controller : Object
{
    id namePanel, nameField, frontItem, hideItem;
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
    selected = dropTab = dropSlot = dropOn = dragTab = dragItem = hoverTab = -1;
    types[0] = NXFilenamePboardType;
    [self registerForDraggedTypes:types count:1];
    [self setOpaque:YES];
    return self;
}

- (BOOL)acceptsFirstMouse { return YES; }
- (int)selected { return selected; }

- drawSelf:(const NXRect *)rects :(int)n
{
    dr_shelf(sh, &front, dropOn >= 0 ? dropOn : selected, dropTab, dropSlot);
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
    int r, t, i, n = 0;

    if (la_failed()) NXBeep();                  /* something could not be opened */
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
        /* during a drag it is too late to ask for what is on the other tabs */
        for (t = 0; t < sh->ntabs; t++)
            for (i = 0; i < sh->tabs[t].nitems; i++)
                if (file_exists(sh->tabs[t].items[i].path)) icon_for(sh->tabs[t].items[i].path);
    }
    return [self perform:@selector(watch:) with:self afterDelay:(int)((search ? PAUSE : WATCH) * 1000) cancelPrevious:YES];
}

/* not -mainScreen: that is where the key window is */
static int screens(sh_rect *r)
{
    const NXScreen *s;
    int i, n;

    [NXApp getScreens:&s count:&n];
    if (n > SH_SCREENS) n = SH_SCREENS;
    for (i = 0; i < n; i++) {
        r[i].x = (int)s[i].screenBounds.origin.x; r[i].y = (int)s[i].screenBounds.origin.y;
        r[i].w = (int)s[i].screenBounds.size.width; r[i].h = (int)s[i].screenBounds.size.height;
    }
    return n;
}

- resize
{
    sh_rect all[SH_SCREENS], p;
    NXRect r;

    p = sh_place(sh, all, screens(all));
    NXSetRect(&r, (float)p.x, (float)p.y, (float)p.w, (float)p.h);
    [panel placeWindowAndDisplay:&r];
    return self;
}

/* ---- hiding at the edge ---- */

- slide:(BOOL)coming
{
    NXRect f;
    int k, way;

    [panel getFrame:&f];
    way = sh->row + (int)f.size.height;
    if (coming) {
        [self display];
        if (!sh->under) [panel moveTo:f.origin.x :sh->base - f.size.height];
        [panel orderFrontRegardless];
    }
    for (k = 1; k <= STEPS && !sh->under; k++) {
        [panel moveTo:f.origin.x :(float)(sh->base + sh->row) - way * (coming ? STEPS - k : k) / STEPS];
        NXPing();
        usleep(12000);
    }
    if (!coming) [panel orderOut:self];
    away = !coming;
    return self;
}

/* shows the shelf at least this long */
- comeFor:(double)delay
{
    leave = seconds() + delay;
    if (away && ![NXApp isHidden]) [self slide:YES];
    return self;
}

/* The kit reports the pointer only over our own windows, and there is none when the shelf is away. */
- peek:sender
{
    NXRect f;
    float x, y;
    double now = seconds();

    if (!sh->hiding) return [self comeFor:0.0];
    if (![NXApp isHidden]) {
        PScurrentmouse(0, &x, &y);              /* 0: in the coordinates of the screen */
        [panel getFrame:&f];
        if (dragItem >= 0 || clicking || sh_wanted(sh, (int)(x - f.origin.x), (int)y - sh->base, away)) {
            if (away) [self slide:YES];
            if (leave < now + LINGER) leave = now + LINGER;
        } else if (!away && now > leave) [self slide:NO];
    }
    return [self perform:@selector(peek:) with:self afterDelay:(int)(PEEK * 1000) cancelPrevious:YES];
}

- selectTab:(int)t
{
    if (t != sh->current) selected = -1;
    if (sh_select_tab(sh, t)) [self changed];
    return self;
}

- openItem:(int)i
{
    char *p;

    if (i < 0 || i >= sh->tabs[sh->current].nitems) return self;
    p = sh->tabs[sh->current].items[i].path;
    if (!file_exists(p)) {                      /* look for it once more */
        sh_retry(sh);
        NXBeep();
        return self;
    }
    return [self open:&p count:1 with:NULL];
}

/* An application that starts comes to the front only if no other is active then, and only the active
 * one can give its turn away.  So: take the turn, give it away, and have the files opened. */
- open:(char **)files count:(int)n with:(const char *)app
{
    start *s = (start *)malloc(sizeof(start));
    int i;

    if (!s) return self;
    s->app = app ? NXCopyStringBuffer(app) : NULL;
    s->files = (char **)malloc((n + 1) * sizeof(char *));
    s->n = n;
    for (i = 0; i < n; i++) s->files[i] = NXCopyStringBuffer(files[i]);
    if (![NXApp isActive]) [NXApp activateSelf:YES];
    return [self perform:@selector(launch:) with:(id)s afterDelay:(int)(TURN * 1000) cancelPrevious:NO];
}

- launch:what
{
    start *s = (start *)what;
    int i;

    [NXApp deactivateSelf];
    if (!la_open(program, s->app, s->files, s->n)) NXBeep();
    for (i = 0; i < s->n; i++) free(s->files[i]);
    free(s->files);
    if (s->app) free(s->app);
    free(s);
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

/* What dropping the files on item i would do to them, or NULL. */
- (const char *)verbFor:(int)i mask:(int)mask
{
    const char *c = sh->tabs[sh->current].items[i].path, *p;

    if (rearranging || !file_exists(c) || !carried || !*carried) return NULL;
    if (sh_is_app(c)) return carriesApp ? NULL : OPEN;  /* applications do not open each other */
    if (![folders isKey:c] || access(c, 2) != 0) return NULL;
    for (p = carried; *p; p += strlen(p) + 1)
        if (*p != '/' || !sh_fits(p, c)) return NULL;
    /* the mask says which of Command, Alternate and Control are down, if any */
    if (mask & NX_DragOperationGeneric)
        return (mask & NX_DragOperationCopy) && !sh_same_disk(carried, c) ? WSM_COPY_OPERATION : WSM_MOVE_OPERATION;
    if (mask & NX_DragOperationCopy) return WSM_COPY_OPERATION;
    if (mask & NX_DragOperationLink) return WSM_LINK_OPERATION;
    return NULL;
}

- (NXDragOperation)track:(id <NXDraggingInfo>)sender
{
    NXPoint p = [sender draggingLocation];
    int mask = [sender draggingSourceOperationMask];
    const char *types[1];
    double now = seconds();
    int i, tab = -1, slot = -1, on = -1;

    verb = NULL;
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
    if (verb && !strcmp(verb, WSM_MOVE_OPERATION)) return NX_DragOperationGeneric;
    if (verb && !strcmp(verb, WSM_COPY_OPERATION)) return NX_DragOperationCopy;
    if (verb && !strcmp(verb, WSM_LINK_OPERATION)) return NX_DragOperationLink;
    /* else the file itself stays where it is, whatever the cursor says */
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
    return [self doLater];
}

- doLater
{
    char *names, dir[1100];
    job *todo = later;          /* another drag may begin while the Workspace Manager works */
    const char *clash = NULL, *in = NULL;
    int n = nlater, k, first, len, d, clashes = 0;
    BOOL all = YES;

    later = NULL;
    nlater = 0;
    for (k = 0; k < n; k++) {
        if (!strcmp(todo[k].what, OPEN)) {
            char **files = (char **)malloc((n - k) * sizeof(char *));

            if (!files) { all = NO; continue; }
            first = k;
            files[0] = todo[k].file;
            /* together, or the application might be started twice */
            for (; k + 1 < n && !strcmp(todo[k + 1].what, OPEN) && !strcmp(todo[k + 1].with, todo[first].with); k++)
                files[k + 1 - first] = todo[k + 1].file;
            [self open:files count:k - first + 1 with:todo[first].with];
            free(files);
            continue;
        }
        /* Files from one folder are one operation.  It would do nothing at all, and not say why, if
         * there was something with the name of one of them. */
        d = dir_length(todo[k].file);
        len = strlen(todo[k].file + d) + 1;
        for (first = k; k + 1 < n && !strcmp(todo[k + 1].what, todo[first].what) && !strcmp(todo[k + 1].with, todo[first].with)
             && dir_length(todo[k + 1].file) == d && !strncmp(todo[k + 1].file, todo[first].file, d); k++)
            len += strlen(todo[k + 1].file + d) + 1;
        names = (char *)malloc(len);
        if (!names || d >= (int)sizeof dir) { all = NO; if (names) free(names); continue; }
        strncpy(dir, todo[first].file, d);
        dir[d > 1 ? d - 1 : 1] = '\0';
        names[0] = '\0';
        for (; first <= k; first++) {
            if (sh_clashes(todo[first].file, todo[first].with)) {
                if (!clashes++) { clash = todo[first].file + d; in = sh_basename(todo[first].with); }
                continue;
            }
            if (names[0]) strcat(names, "\t");
            strcat(names, todo[first].file + d);
        }
        if (names[0] && [[Application workspace] performFileOperation:todo[k].what source:dir destination:todo[k].with
                                     files:names options:""] < 0) all = NO;
        free(names);
    }
    if (clashes) {
        [NXApp activateSelf:YES];
        if (clashes == 1) NXRunAlertPanel("Tabbycat", "\"%s\" already has something called \"%s\".  The file has been left where it was.",
                                          "OK", NULL, NULL, in, clash);
        else NXRunAlertPanel("Tabbycat", "\"%s\" already has something called \"%s\", and so on for %d files.  They have been left where they were.",
                             "OK", NULL, NULL, in, clash, clashes);
    } else if (!all) NXBeep();
    for (k = 0; k < n; k++) { free(todo[k].with); free(todo[k].file); }
    if (todo) free(todo);
    return self;
}

- endTracking
{
    over = NO;
    dropTab = dropSlot = dropOn = hoverTab = -1;
    return [self display];
}

- (NXDragOperation)draggingEntered:(id <NXDraggingInfo>)sender
{
    BOOL ours = [sender draggingSource] == self;
    const char *p;

    if (carried) free(carried);
    carried = dragged_paths(sender);
    dragging = over = YES;
    carriesApp = rearranging = NO;
    for (p = carried; p && *p; p += strlen(p) + 1) {
        if (sh_is_app(p)) carriesApp = YES;
        if (ours && (carriesApp || [folders isKey:p])) rearranging = YES;
    }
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
    const char *p;
    BOOL ok = NO;

    if (dropOn < 0 && [sender draggingSource] == self && dragItem >= 0) {
        ok = sh_move(sh, dragTab, dragItem, t, at);
    } else {
        for (p = carried; p && *p; p += strlen(p) + 1) {
            if (dropOn >= 0) {                  /* the shelf stays as it is */
                if (do_later(verb, sh->tabs[sh->current].items[dropOn].path, p)) ok = YES;
            } else if (sh_put(sh, t, p, at)) {
                ok = YES;
                if (at >= 0) at = sh_find(sh, t, p) + 1;
            }
        }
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
            [self comeFor:2.0];         /* folded, it is no longer under the pointer */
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

- nameHiding { [hideItem setTitle:sh->hiding ? "Don't Hide at Edge" : "Hide at Edge"]; return self; }

- toggleHiding:sender
{
    sh->hiding = !sh->hiding;
    [self nameHiding];
    [view changed];
    [view comeFor:1.5];
    [view peek:self];
    return self;
}

- nextScreen:sender
{
    sh_rect all[SH_SCREENS];

    sh_next_screen(sh, screens(all));
    [view changed];
    [view resize];
    [view comeFor:2.0];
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
    sh_rect all[SH_SCREENS];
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
    hideItem = [self menu:bar item:"Don't Hide at Edge" action:@selector(toggleHiding:) key:0];
    if (screens(all) > 1) [self menu:bar item:"Next Screen" action:@selector(nextScreen:) key:0];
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
    folders = [[HashTable alloc] initKeyDesc:"*" valueDesc:"!"];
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
    [self nameHiding];
    [view watch:self];
    [view comeFor:2.0];         /* so that one sees where it goes */
    [view peek:self];
    return self;
}

- appWillTerminate:sender { sh_save(sh, shelfFile); return self; }
- appDidInit:sender { return [self start]; }

/* files may have come and gone while another application was in front */
- appDidBecomeActive:sender
{
    [view display];
    [view comeFor:2.0];         /* the menu is about what is on it */
    return self;
}
@end

/* The second process of launch.h: asks for these to be opened, waits, and says whether they were. */
static int open_all(const char *app, char **files, int n)
{
    id ws = [Application workspace];
    int i, bad = 0;

    for (i = 0; i < n; i++)
        if (strcmp(app, "-") ? ![ws openFile:files[i] withApplication:app]
            : sh_is_app(files[i]) ? ![ws launchApplication:files[i]] : ![ws openFile:files[i]]) bad = 1;
    return bad;
}

int main(int argc, char *argv[])
{
    program = argv[0];
    if (argc > 3 && !strcmp(argv[1], LA_FLAG)) return open_all(argv[2], argv + 3, argc - 3);
    [Application new];
    controller = [[Controller alloc] init];
    [NXApp setDelegate:controller];
    [controller buildMenu];             /* the kit shows the menu when it starts */
    [NXApp run];
    [NXApp free];
    return 0;
}
