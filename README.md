# Tabbycat

A tabbed shelf for NeXTSTEP 3.3 and OPENSTEP 4.2, after the one in the OPENSTEP 4.0 prerelease. It lies in the middle of
the bottom of the screen, three quarters as wide, above the row where application icons and miniwindows go, and holds
files, folders and applications dragged from the Workspace Manager.

![Tabbycat on OPENSTEP 4.2, in colour](docs/openstep42.png)

![Tabbycat on NeXTSTEP 3.3, in four greys](docs/nextstep33.png)

## Using it

- **Drag** something from the File Viewer onto the shelf, or onto a tab. The black line shows where it will go. The
  file itself is not moved or copied; the shelf only remembers where it is.
- **Double-click** an item to open it.
- **Drop files on an application** on the shelf to open them with it, or **on a folder** to move them there; what they
  would go to lights up. As in the File Viewer, files from another disk are copied, Alternate always copies, Control
  makes a link and Command always moves. (On a PC keyboard, Alternate is the right Alt key and Command the left one.)
  - Between two icons there is still room to put something down on the shelf.
  - Nothing is ever replaced: a file whose name is taken in the folder stays where it was, and Tabbycat says so.
  - An application that cannot read a file is started all the same and may say nothing.
  - Applications do not open one another, and applications and folders dragged from the shelf itself are only
    rearranged.
- **Drag an item** along the shelf to reorder it, or onto another tab to move it there. Wait over a tab for a moment
  and it comes to the front. Dragged to the Workspace Manager or another application, it is that file.
- **Drag an item off** and drop it where nothing takes it, and it is gone from the shelf (the file is not touched).
- **+** makes a new tab. The Tab menu renames, moves and removes the front one.
- **Click the front tab** to fold the shelf down to its tabs, and again to bring it back.
- **Hide at Edge** in the menu makes the shelf slide away when it is not in use. Move the pointer to the bottom edge of
  the screen, below where the shelf was, and it comes back, also while dragging something. **Don't Hide at Edge** turns
  that off again.
- **Next Screen**, in the menu when there is more than one, moves the shelf to the next screen, where it lies at the
  very bottom. The choice is kept; if that screen is not there another time, the shelf is on the main one.
- **Don't Keep in Front** in the menu lets other windows cover the shelf.
- **Move or rename a file** and its item follows within some seconds, as long as the file stays on the same disk. That
  goes for folders and what is in them, and for what was moved while Tabbycat was not running.
- An item whose file is missing is shown in grey. That is so for a file in the Recycler, deleted, or moved to another
  disk. Double-click the item to have it looked for again.

The contents are kept in `~/Library/Tabbycat.shelf`, a text file that both systems read, saved after every change.
To have the shelf at every login, put Tabbycat in the Dock and turn on its automatic launch in the Workspace
Manager's preferences.

## Installing

`Tabbycat-0.7.1-NS33-NIHS.tar.gz` is for NeXTSTEP 3.3 on NeXT, Intel, HP PA-RISC and SPARC; `Tabbycat-0.7.1-OS42-NIS.tar.gz`
is for OPENSTEP 4.2 on NeXT, Intel and SPARC. Both are on the
[releases page](https://github.com/jadenekotenshi/Tabbycat/releases). On the machine itself:

    gzip -dc Tabbycat-0.7.1-NS33-NIHS.tar.gz | tar xf -

Then double-click `Tabbycat.pkg` for the Installer. It puts Tabbycat in `/LocalApps`, for the processor of that machine
unless more are chosen.

## Building

With the system's own `make` and `cc`:

    make -f Makefile.nextstep       # NeXTSTEP 3.3
    make -f Makefile.openstep       # OPENSTEP 4.2

then `... install` for `/LocalApps`, or `... fat` for every processor. `... dist` makes the archives above, with the
fat build as an Installer package. For a fat build on 4.2 the system itself
must have been installed for every processor: the developer tools and libraries, then User Patch 4 and Developer
Patch 4, whose AppKit and Foundation replace those before them. `make test` runs the core's tests on any
machine.

## How it is made

- `core/shelf.c`: tabs, items, the saved file, and where everything is on the screen. Plain C89, tested without a NeXT.
- `core/track.c`: following files that are moved. Each item's disk and inode number are kept with it. Every three
  seconds the shelf looks whether the files are there; for one that is not, it searches its disk for the number, from the
  old place outwards, 40 ms at a time. For a deleted file that means the whole disk, once, which can take minutes.
- `core/launch.c`: opening things. The Workspace Manager answers only when the application is up, so a second, short-lived
  Tabbycat process asks and waits, while the shelf carries on.
- `ui/draw.m`: the drawing, in PostScript operators that both systems have.
- `nextstep/Tabbycat.m`, `openstep/Tabbycat.m`: the window, mouse, dragging, menus. The same program twice, as the
  two Application Kits share no class names. A change to one usually belongs in the other.

Four things learned on the machines:

- While something is dragged over the shelf, the Workspace Manager waits for our answer. Asking it anything then (an
  icon, say) leaves both waiting for each other. So nothing is asked before the drag is over: see `dragging`.
- An application that opens a file comes to the front only if the one that asked was active and steps back. After a drag
  from the File Viewer that is not us, so we become active first: see `open`.
- An icon comes in whatever size its maker chose, and has to be scaled to 48 by 48 here.
- On 3.3, views in a new window do not draw until the *window* has been sent `display`.

## State

Version 0.7.1, tried on Intel in emulators so far. Version 0.7 works on NeXTSTEP 3.3 on HP PA-RISC and Intel, and on
OPENSTEP 4.2 on NeXT, Intel and SPARC. The NeXTSTEP 3.3 build for NeXT and SPARC links, but hasn't been tried.

More than one screen has been tried only by letting Tabbycat take the parts of one screen for several, never with real
ones.

## Licence

MIT: see `LICENSE`.
