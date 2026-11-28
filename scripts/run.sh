#!/bin/sh
# Builds the bundle and opens it.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
"$root/scripts/bundle.sh"
open "$root/dist/Achroma.app"
