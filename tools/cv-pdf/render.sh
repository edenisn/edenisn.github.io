#!/usr/bin/env bash
#
# Renders source/cv-<locale>.pdf from the already built site, using the print
# rules in site.css.scss. The result is committed so that serving the site
# stays a matter of copying static files.
#
#   bundle exec middleman build && tools/cv-pdf/render.sh
#
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"

# A different port every run. Chrome's HTTP cache is keyed by the full URL, so
# reusing one port makes it print the previous stylesheet after a CSS change.
port=$((4300 + RANDOM % 300))

if [ -x "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" ]; then
  chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
else
  chrome="$(command -v google-chrome || command -v chromium)" || {
    echo "Google Chrome or Chromium is required to render the CV PDFs." >&2
    exit 1
  }
fi

if [ ! -f "$root/build/cv/index.html" ] || [ ! -f "$root/build/en/cv/index.html" ]; then
  echo "Built CV pages are missing: run 'bundle exec middleman build' first." >&2
  exit 1
fi

scratch="$(mktemp -d)"

# Pages reference stylesheets with root-absolute paths, so the build has to be
# served over HTTP; under file:// Chrome would look for /stylesheets at the
# root of the filesystem and print an unstyled page.
python3 -m http.server "$port" --bind 127.0.0.1 --directory "$root/build" >"$scratch/httpd.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; rm -rf "$scratch"' EXIT

base_url="http://127.0.0.1:$port"
for _ in $(seq 40); do
  kill -0 "$server" 2>/dev/null || break
  curl -sf -o /dev/null "$base_url/cv/" && break
  sleep 0.25
done
if ! kill -0 "$server" 2>/dev/null ||
   ! curl -sf -o /dev/null "$base_url/cv/" ||
   ! curl -sf -o /dev/null "$base_url/en/cv/"; then
  echo "The local server could not serve both CV pages." >&2
  cat "$scratch/httpd.log" >&2
  exit 1
fi

render() {
  local lang="$1" path="$2" attempt out log pid waited
  out="$scratch/cv-$lang.pdf"

  for attempt in 1 2; do
    log="$scratch/chrome-$lang-$attempt.log"
    rm -f "$out"
    "$chrome" --headless --disable-gpu --disable-dev-shm-usage --no-pdf-header-footer \
      --user-data-dir="$scratch/profile-$lang-$attempt" \
      --no-first-run --no-default-browser-check \
      --disable-background-networking --disable-component-update \
      --disable-extensions --disable-sync \
      --print-to-pdf="$out" "$base_url$path" >"$log" 2>&1 &
    pid=$!

    # Chrome can linger after writing the PDF on macOS.
    for waited in $(seq 90); do
      grep -q 'bytes written to file' "$log" && break
      kill -0 "$pid" 2>/dev/null || break
      sleep 1
    done
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true

    # Chrome can successfully print its own error page when localhost fails.
    if [ -s "$out" ] && tail -c 1024 "$out" | grep -aq '^%%EOF' &&
       ! grep -aqF '/Title (127.0.0.1)' "$out"; then
      return 0
    fi

    echo "Chrome failed to render cv-$lang.pdf (attempt $attempt, ${waited}s)." >&2
    cat "$log" >&2
  done
  return 1
}

render ru /cv/
render en /en/cv/

for lang in ru en; do
  mv "$scratch/cv-$lang.pdf" "$root/source/cv-$lang.pdf"
  echo "source/cv-$lang.pdf ($(wc -c <"$root/source/cv-$lang.pdf" | tr -d ' ') bytes)"
done
