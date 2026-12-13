# 2250: decode the shared preferences file per key

The file is shared with Star Desktop and other versions. The synthesized decoder threw for one unknown enum case or one
wrong-typed value, so `initialize()` marked the whole file unreadable and `save()` refused every write. Decision: a
hand-written `init(from:)` decodes each key with a lenient helper that logs and returns nil. A pin test compares the stored
properties (Mirror) with the keys decoded. Desktop already reads per key; no change there. A file that is not a JSON object
still goes to `markUnreadable`.
