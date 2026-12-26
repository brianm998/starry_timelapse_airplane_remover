# 3774 — Folder picker helpers: secondary event loop, input dropped, window as owner

The Windows and Linux folder pickers are helper processes (PowerShell, zenity, kdialog), and waiting for one on the event thread froze
star's window.

- `chooseDirectory` stays synchronous. The helper runs on its own thread while the event thread pumps a `SecondaryLoop`, as it already
  does under `FileDialog` and `JFileChooser`, so no caller had to become asynchronous.
- A helper process is not modal to the JVM, so a pushed `EventQueue` drops key, mouse, wheel and window-closing events until it returns.
  This prevents a second picker or a quit underneath the first. `MouseEvent` subclasses are let through (drag-and-drop uses one).
- The helper gets star's window: `HWND` for PowerShell (`STAR_OWNER`, raised to its root window in the script), the top-level X11 id for
  zenity and kdialog (`--attach`). The X11 id comes from the AWT peer by reflection, which needs `--add-opens` in the Linux app's JVM
  arguments. With no id the picker opens unowned, and a Linux helper that fails with `--attach` is tried again without it.
