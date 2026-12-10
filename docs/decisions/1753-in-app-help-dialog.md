# 1753: in-app help dialog (#1744)

**Decision.** The help sheet hangs off the window root (`ContentView`) in the gui and is a root overlay in `StarApp` on the desktop, so it opens
from any mode. The gui builds `SystemReport.current(client: "gui")` itself and calls `HelpRequestClient`; the desktop asks the daemon
(`getSystemReport("desktop", extra)`, `submitHelp`) with `extra` = `jvm.version`, `jvm.vendor`, `desktop.version`. Both show the report's entries
as `key: value` lines and send the same entries (the gui sends the dictionary of the preview's entries; the daemon rebuilds the report from the
same inputs).

Test ids use the namespace `helpdialog.*`, not `help.*`: the id-registry scan matches any literal that starts with a registered namespace, and
`help.*` is also the catalogue's prefix.

The Dutch table's "Help" equals English (same word in Dutch), the only same-as-English addition.

**Verification.** gui `HelpRequestViewModelTests`, `CommandTableTests`, `IdRegistryTests`; desktop `HelpDialogTest`, `CommandTableTest`, `IdRegistryTest`; `python3 i18n/check.py`.
