# Screenshots: replacing Shottr

Researched against Shottr 1.10.0, its interface text and settings, and the public pages at
[shottr.cc](https://shottr.cc/), [release notes](https://shottr.cc/newversion.html)
and [FAQ](https://shottr.cc/kb/faq).

## Defaults

The Shottr setup these defaults were taken from.

| Setting | Value | Goatd default |
| --- | --- | --- |
| Capture area | ⇧⌘2 | Same |
| Copy text from screen | ⇧⌘1 | Same |
| Full screen | No shortcut | ⇧⌘7 |
| After a capture | Open the editor; no automatic copy or save | Same |
| Esc in the editor | Copy, then close | Same |
| Save folder | `~/Pictures/screenshots` | Same |
| Uploads (cloud, S3) | Never configured | Not built |
| History | Last 6 captures | Every capture, still editable |

## Feature map

| Area | Shottr | Goatd |
| --- | --- | --- |
| Area capture on a frozen screen, square lock, keyboard nudge | Yes | Yes |
| Window, full screen, repeat area | Yes | Yes |
| Scrolling capture | Automatic, manual fallback | Manual by default, automatic with Accessibility |
| Copy text and QR codes | Yes | Yes |
| Arrow, line, box, oval, pen, highlighter, text, counter | Yes | Yes |
| Filled shapes | Yes | Yes |
| Text on a background | Yes | No, text is always plain |
| Pixelate, blur, cover, erase | Yes | Yes |
| Spotlight, magnifier, ruler, color picker | Yes | Yes |
| Rotate, resize, crop, paste image, add capture | Yes | Yes |
| Drag out, Save As | Yes | Yes |
| Restore a capture with its markup | Yes | Yes |
| **One key for area and window** | Separate shortcuts | Click a window or drag an area from the same shortcut |

## Left out on purpose

- Cloud and S3 upload, accounts, license checks and telemetry. Goatd has no network code.
- Before/after GIF, contrast checker, hand-drawn style, printing. Not needed.
- Backdrops, automatic hiding of sensitive text and pinning to the screen. Built, then
  removed as unused. Blur, Block and Erase still hide an area you mark yourself.
- Delayed capture. Captures are always instant.
- Magnifier next to the pointer while selecting. It gets in the way.
- Upward automatic scrolling. Start at the top instead.

## Decisions

- Copying the picture closes the editor: the Copy button, Copy area, ⌘C and Esc all do it.
  Reopen the capture from Recent to change or delete its marks. With characters highlighted
  in a text, ⌘C copies those and the editor stays open.
- **Freeze first.** Displays are captured before the selection appears. Menus and hover
  states survive, and an area is cut from the pixels that were on screen. A clicked
  window is the exception: it is captured on its own, so windows in front of it are left out.
- **Nothing is lost on close.** Each capture keeps its original pixels and its markup in
  `~/Library/Application Support/Goatd/History`, so closing never asks about unsaved work.
  Edits are written within a second, also while text is being typed. Nothing expires and
  there is no limit; a capture goes away only when you delete it from Recent.
- **Delete means Trash.** Deleting in Recent or the Library moves the files to the macOS
  Trash and offers Undo. A capture that is open in the editor is never deleted.
- **Every capture opens its own editor.** Taking another one never replaces or closes an
  editor that is already open.
- **Text sits in a box you can shape.** New text wraps at a comfortable length or at the
  edge of the picture. The four corner dots set the width, the height follows, and words are
  not split. The fifth dot, below the box, drags out an arrow to what the text is about.
  Moving the text leaves the arrow's tip in place; dragging the tip back onto the text
  removes it. Size changes with the slider or `[` and `]`.
- **The image grows to fit its marks.** There is empty space around every capture. A mark
  placed there extends the image on that side, just far enough, and the image shrinks back
  when the mark moves inside or goes away. The added space continues a plain
  page background, or else is white, or near black for a dark capture. It switches when a
  mark would be hard to see on it. A crop is final: marks it
  cuts stay cut until they are moved.
- **Cropped pixels stay out.** Extending the canvas after a crop does not bring them back.
- **No color in the interface.** Icons and controls are ink on paper. The only color on
  screen is the capture and its marks.
- **Scrolling works without Accessibility.** You scroll and Goatd joins the frames.
  Automatic scrolling needs the extra permission because it sends scroll events.
