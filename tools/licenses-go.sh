#!/bin/bash
# The full license and notice texts of every Go module linked into LibXray, to standard output. Kit
# (ipsurf.invalid/ipsurfkit) is this app's own code, under its license.
#   tools/licenses-go.sh <binding module of tools/build-libxray.sh>
set -euo pipefail
cd "$1"
texts() { # dir -> license, copying and notice files of that directory
    find "$1" -maxdepth 1 -type f \( -iname 'LICEN[CS]E*' -o -iname 'COPYING*' -o -iname 'NOTICE*' -o -iname 'PATENTS*' \) | sort
}
# A person's e-mail address in a copyright line is left out: the notice is the year and the name,
# and the original file is at the component's source named in its heading.
show() { sed -E 's/ ?<[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+>//g' "$1"; }
GOFLAGS=-mod=mod GONOSUMDB=ipsurf.invalid GOPROXY=off go list -deps -f '{{with .Module}}{{.Path}} {{.Version}} {{.Dir}}{{end}}' \
    github.com/xtls/libxray ipsurf.invalid/ipsurfkit golang.org/x/mobile/bind/seq |
    sort -u | while read -r path version dir; do
        [ -n "$dir" ] || continue
        [ "$path" = ipsurf.invalid/ipsurfkit ] && continue
        files=$(texts "$dir")
        [ -n "$files" ] || { echo "no license file in $path $version" >&2; exit 1; }
        printf '=== %s %s (Go module, linked into LibXray) ===\n\n' "$path" "$version"
        for f in $files; do show "$f"; printf '\n\n'; done
    done
printf '=== Go standard library %s ===\n\n' "$(go env GOVERSION)"
cat "$(go env GOROOT)/LICENSE"
printf '\n\n'
[ ! -f "$(go env GOROOT)/PATENTS" ] || { cat "$(go env GOROOT)/PATENTS"; printf '\n\n'; }
