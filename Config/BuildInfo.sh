#!/bin/sh
set -eu

# The renewal snapshot has no .git directory. Prefer its archived revision
# even if the snapshot happens to live inside another repository.
revision=$(cat "$SRCROOT/Config/Revision.txt")
case "$revision" in
    '$Format:'*)
        revision=""
        if [ -e "$SRCROOT/.git" ]; then
            revision=$(/usr/bin/git -C "$SRCROOT" log -1 --format='%H %ct' HEAD)
        fi
        ;;
esac

output=$SCRIPT_OUTPUT_FILE_0
/usr/bin/plutil -create xml1 "$output"
/usr/bin/plutil -insert built -integer "$(date +%s)" "$output"
if [ -n "$revision" ]; then
    /usr/bin/plutil -insert revision -string "${revision% *}" "$output"
    /usr/bin/plutil -insert published -integer "${revision##* }" "$output"
fi
