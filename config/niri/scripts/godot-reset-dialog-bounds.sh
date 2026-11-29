#!/bin/sh
# Reset Godot's saved dialog bounds for a project.
#
# Godot stores floating dialog positions/sizes in:
#   <project>/.godot/editor/project_metadata.cfg
# under the [dialog_bounds] section.
#
# Those bounds are not compatible with Single Window Mode: an old floating
# window size can be restored as a tiny embedded window in the top-left corner.
# Removing the section makes Godot use its default centered dialog size again.
#
# Usage: godot-reset-dialog-bounds.sh /path/to/godot/project

set -eu

project=${1:?usage: godot-reset-dialog-bounds.sh /path/to/godot/project}
metadata="$project/.godot/editor/project_metadata.cfg"

[ -f "$metadata" ] || exit 0

mode=$(stat -c '%a' "$metadata")
tmp=$(mktemp "${metadata}.XXXXXX")

awk '
    /^\[dialog_bounds\]$/ { skip = 1; next }
    skip && /^\[/        { skip = 0 }
    !skip                { print }
' "$metadata" > "$tmp"

chmod "$mode" "$tmp"
mv "$tmp" "$metadata"
