#!/usr/bin/env bash
# Language-neutral end-to-end smoke test for every InlineHtmlImages port.
# Uses the sample html + images in test.zip. Exits non-zero on the first failure.
#
# Usage:  tests/smoke-test.sh <program> [args...]
#   tests/smoke-test.sh dotnet/publish/win-x64/InlineHtmlImages.exe
#   tests/smoke-test.sh kotlin/build/install/inlinehtmlimages/bin/inlinehtmlimages
#   tests/smoke-test.sh swift/.build/release/inlinehtmlimages
set -euo pipefail

[ $# -gt 0 ] || { echo "usage: $0 <program> [args...]" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
zip=${TEST_ZIP:-$here/../test.zip}
prog=("$@")
if [[ "${prog[0]}" == */* ]]; then   # make a relative program path absolute
    prog[0]="$(cd "$(dirname "${prog[0]}")" && pwd)/$(basename "${prog[0]}")"
fi
py=$(command -v python3 || command -v python) || { echo "python is required to unzip test.zip" >&2; exit 2; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
"$py" -m zipfile -e "$zip" "$work"
cd "$work/test"

run()  { echo "> InlineHtmlImages $*"; "${prog[@]}" "$@" || { echo "FAILED (exit $?): $*" >&2; exit 1; }; }
ok()   { echo "  ok: $1"; }
fail() { echo "ASSERT FAILED: $1" >&2; exit 1; }
has()  { grep -Eq -- "$2" "$1"; }

# Help must succeed.
run -help > /dev/null

# Embed, run from another directory: image paths resolve relative to the html file.
(cd "$work" && run -embed -in test/test.html -out test/embeded.html)
! has embeded.html '<img [^>]*src="image[0-9]' || fail "all <img> local images embedded"; ok "all <img> local images embedded"
! has embeded.html 'url\("image'               || fail "background url embedded";        ok "background url embedded"
has embeded.html 'data:image/'                 || fail "html contains data uris";        ok "html contains data uris"

# Existing output without -ok must fail and leave the file untouched.
cp embeded.html embeded.bak
if "${prog[@]}" -embed -in test.html -out embeded.html > /dev/null 2>&1; then fail "refuses to overwrite without -ok"; fi
ok "refuses to overwrite without -ok"
cmp -s embeded.html embeded.bak || fail "existing output untouched"; ok "existing output untouched"

# Exclude with globs.
run -embed -in test.html -out excluded.html -exclude '*.gif|image2.png'
has excluded.html 'src="image1.gif"'        || fail "gif excluded";         ok "gif excluded"
has excluded.html 'src="image2.png"'        || fail "image2.png excluded";  ok "image2.png excluded"
! has excluded.html '<img src="image3.png"' || fail "image3.png embedded";  ok "image3.png still embedded"

# Extract round trip.
run -extract -in embeded.html -out raw.html -ok
[ -f cnvimage100.png ]       || fail "extracted cnvimage100.png"; ok "extracted cnvimage100.png"
! has raw.html 'base64'      || fail "raw.html has no base64";    ok "raw.html has no base64 data"
has raw.html 'src="cnvimage' || fail "raw.html references files"; ok "raw.html references extracted files"

# Summary of each.
for f in test.html embeded.html raw.html; do run -summary -in "$f"; done

# Raw base64 round trip must be byte identical.
mkdir b64
run -toB64   -in 'image*.png' -out 'b64/*.b64'
run -fromB64 -in 'b64/*.b64'  -out 'b64/*.png'
for png in image*.png; do
    cmp -s "$png" "b64/$png" || fail "base64 round trip $png"; ok "base64 round trip $png"
done

echo
echo "Smoke test PASSED"
