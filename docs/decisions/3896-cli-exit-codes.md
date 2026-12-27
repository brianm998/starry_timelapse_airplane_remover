# 3896 cli exit codes: 64 is only for a wrong command line

Task #4041. `ValidationError` (usage text, exit 64) is for arguments that are wrong. Anything that fails while acting
on a correct command line (download, missing ffmpeg, saved config that is missing or unreadable, a render target that
the saved config shows to be the source video) throws `RunFailure`: the message on stderr, exit 1, no usage text.

Running star with no input stays a usage error. A script that matched 64 for the failures above must match 1.
