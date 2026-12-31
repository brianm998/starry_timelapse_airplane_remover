#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Started by rl_keychain_create in a session of its own: keychain-watchdog.sh <pid> <keychain> <folder>.
# When <pid> is gone, however it ended (a kill of its process group too), removes the temporary
# keychain from the search list, deletes it and removes the folder. Harmless if that already happened.
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
while kill -0 "$1" 2>/dev/null; do sleep 1; done
rl_keychain_remove "$2"
rm -rf "$3"
