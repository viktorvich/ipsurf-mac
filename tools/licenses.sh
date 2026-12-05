#!/bin/bash
# Resources/licenses.txt = tools/licenses-header.txt + the full license and notice texts of the
# components compiled into IPSurf: the Go modules in LibXray (Vendor/LibXray-licenses.txt) and the
# Swift packages the build resolved. Chromium's and CEF's texts are copied from the CEF distribution
# into the app when it is built. Run after tools/setup.sh and tools/build.sh.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
checkouts=${1:-build/derived/SourcePackages/checkouts}
texts() { find "$1" -maxdepth 1 -type f \( -iname 'LICEN[CS]E*' -o -iname 'COPYING*' -o -iname 'NOTICE*' -o -iname 'PATENTS*' \) | sort; }
# A person's e-mail address in a copyright line is left out: the notice is the year and the name,
# and the original file is at the component's source named in its heading.
show() { sed -E 's/ ?<[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+>//g' "$1"; }
{
    cat tools/licenses-header.txt
    printf '\n\nFULL TEXTS\n\n'
    cat Vendor/LibXray-licenses.txt
    for dir in "$checkouts"/*/; do
        name=$(basename "$dir")
        files=$(texts "$dir")
        [ -n "$files" ] || { echo "no license file in Swift package $name" >&2; exit 1; }
        printf '=== %s (Swift package) ===\n\n' "$name"
        for file in $files; do show "$file"; printf '\n\n'; done
    done
} >Resources/licenses.txt.new
mv Resources/licenses.txt.new Resources/licenses.txt
echo "Resources/licenses.txt: $(grep -c '^=== ' Resources/licenses.txt) components"
