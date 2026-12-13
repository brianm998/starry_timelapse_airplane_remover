# 2210: the desktop Gherkin hang is named a client render wedge

## Problem
`gherkin.yml` and the README said stard wedges after frame 0. The dumps read show stard idle and the client's event thread in Skia `_nDrawPicture`.

## Decision
Name the cause a client render loop (BUG-006), fix the part the product owns (the gear's endless transition while the window is hidden), and keep the runner's RENDER WEDGE watchdog.

## Consequences
The headless-runner wedge is unproven fixed; older #53/#54 dumps are unread, so a stard wedge is not excluded. Mac gui unaffected.
