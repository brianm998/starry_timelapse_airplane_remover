# 1495 — Open Recent, and the preferences file in tests

Task #1503.

- **A unit-test host keeps its preferences elsewhere.** The gui test host is the real app with the real `HOME`. With
  `XCTestConfigurationFilePath` set, `UserPreferences.fullPath` is a per-process directory under the temporary directory, so no
  individual test has to remember to redirect it. Desktop tests redirect `user.home` themselves, and
  `PreferencesTestIsolationTest` fails one that does not.
- **A sequence is recent once its config.json is on disk**, not once it has loaded, so that a load that is stopped or quit during
  is still listed. Recording it again at the end of a load adds nothing.
- **stard says when that is**, with `OpenProgress.config_written` (field 5): it writes the config, so a client would otherwise
  have to guess its path or wait for the open to finish.
- **A sequence whose load then fails stays listed.** Its config.json exists and can be opened again. In the desktop client this
  includes a folder stard cannot read a first frame from, since stard writes the config before reading one.
