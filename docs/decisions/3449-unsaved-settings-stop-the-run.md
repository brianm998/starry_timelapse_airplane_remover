# Unsaved settings are reported, and do not start a run

The desktop client discarded the result of writing a setting, so a run could start with the old values, and `ConfigManager`
only logged a failed disk write.

- Desktop config edits are serialised in `ConfigEdits` and return why they were not stored; a start that depends on a failed
  edit reports it again and does not happen.
- A failed disk write is posted as a warning from `ConfigManager`, the writer both the daemon and the mac gui use, once per
  session.
