#!/usr/bin/env bash
#
# record-oauth-demo.sh — captures the OAuth + scope-in-use demo video
# required by Google's OAuth consent-screen verification form.
#
# Google's video requirement for the analytics.edit scope:
#   "Provide a YouTube video demonstrating how you'll use the data from
#    these scopes in your app. Your video must include all OAuth
#    clients that you assigned to this project."
#
# This script stages a clean terminal with scripted narration, triggers
# the OAuth browser flow (user clicks Continue in the consent screen),
# then demonstrates BOTH requested scopes actually being used:
#   • analytics.readonly — a run_report READ call returning real GA4
#     data (sessions by date for the last 7 days). This is what the
#     Data API requires; analytics.edit alone cannot call run_report.
#   • analytics.edit — a GA4 admin WRITE call (creates and immediately
#     archives a throwaway custom dimension), which analytics.readonly
#     cannot perform.
# Showing one read + one write proves the two-scope set is minimal:
# each scope does something the other cannot. ffmpeg records the screen
# directly to MP4 via macOS avfoundation. Upload the MP4 to YouTube
# (Unlisted is fine) and paste the URL into the Google Console Data
# Access form.
#
# Usage:
#   export GA_DEMO_PROPERTY_ID=<your GA4 property id>
#   ./scripts/record-oauth-demo.sh
#
# Requires on $PATH:
#   ga-mcp-full, ffmpeg (with avfoundation; the Homebrew build has it),
#   python3 (with the ga-mcp-full package installed)
#
# Why ffmpeg avfoundation instead of QuikGif: QuikGif's free tier caps
# recordings at 30s, which isn't enough for the OAuth browser flow plus
# the create+archive write demo. ffmpeg avfoundation has no such cap
# and ships with the existing dependency set.

set -euo pipefail

for tool in ga-mcp-full ffmpeg python3 claude; do
  command -v "$tool" >/dev/null 2>&1 || { echo "error: $tool not on PATH" >&2; exit 1; }
done

if [ -z "${GA_DEMO_PROPERTY_ID:-}" ]; then
  cat >&2 <<'ERR'
error: GA_DEMO_PROPERTY_ID is not set.

The verification demo creates and immediately archives a throwaway
custom dimension to prove the analytics.edit scope is needed for write
operations (otherwise reviewers may insist on the readonly scope).

Set GA_DEMO_PROPERTY_ID to a GA4 property ID you own and can safely
write to, e.g.:

  export GA_DEMO_PROPERTY_ID=123456789
  ./scripts/record-oauth-demo.sh
ERR
  exit 1
fi

# Detect the avfoundation device index for "Capture screen 0". Index
# differs per machine depending on attached cameras / virtual cams.
#
# Two traps here, both of which silently broke this script before:
#
#   1. `-list_devices true` ALWAYS exits non-zero (251 on this ffmpeg)
#      after printing the list. That is its documented "immediate exit"
#      behaviour, not a failure. Combined with `set -e` and `pipefail`,
#      the command substitution below inherited 251 and killed the whole
#      script before it printed anything at all, so the symptom was an
#      instant, silent return to the prompt. Hence the `|| true`.
#
#   2. The device line looks like:
#        [AVFoundation indev @ 0x7f8] [3] Capture screen 0
#      so splitting on brackets puts the indev banner in field 2 and the
#      index in field 4. Anchor on the numeric bracket that immediately
#      precedes "Capture screen", rather than counting fields, so this
#      does not silently pick up the banner again if the format shifts.
SCREEN_IDX=$(ffmpeg -f avfoundation -list_devices true -i "" 2>&1 \
  | sed -n 's/.*\[\([0-9][0-9]*\)\] Capture screen 0.*/\1/p' \
  | head -1) || true

# Guard against the field-parse regression: anything non-numeric here
# means the format changed and we would hand ffmpeg a bogus device.
case "${SCREEN_IDX}" in
  ''|*[!0-9]*)
    echo "error: could not parse a numeric avfoundation index for 'Capture screen 0'." >&2
    echo "       got: '${SCREEN_IDX}'" >&2
    echo "       Run: ffmpeg -f avfoundation -list_devices true -i \"\"" >&2
    echo "       and confirm screen capture is permitted for this terminal in" >&2
    echo "       System Settings > Privacy & Security > Screen Recording." >&2
    exit 1
    ;;
esac

# Renders `claude -p --output-format stream-json` into a transcript that
# is legible on video: the MCP tool name, its arguments, the size of the
# payload that came back, and the model's answer. Without this the demo
# segment shows only prose, and a reviewer cannot see that a scoped API
# call took place.
FMT=$(mktemp -t ga-mcp-fmt).py
trap 'rm -f "${FMT:?}"' EXIT
cat >"${FMT}" <<'PYFMT'
import json, sys

for line in sys.stdin:
    try:
        obj = json.loads(line)
    except ValueError:
        continue
    msg = obj.get("message")
    if not isinstance(msg, dict):
        continue
    for block in msg.get("content") or []:
        if not isinstance(block, dict):
            continue
        kind = block.get("type")
        if kind == "tool_use":
            name = block.get("name") or ""
            if "ga-mcp-full" not in name:
                continue
            print(f"  [MCP tool call]  {name}")
            for key, value in (block.get("input") or {}).items():
                print(f"      {key} = {json.dumps(value)}")
        elif kind == "tool_result":
            content = block.get("content")
            text = content if isinstance(content, str) else json.dumps(content)
            print(f"  [MCP result]     {len(text)} bytes returned from the Google Analytics API")
        elif kind == "text" and (block.get("text") or "").strip():
            print()
            print(block["text"].strip())
PYFMT

OUTPUT_DIR="${HOME}/Desktop"
STAMP=$(date +%Y%m%d-%H%M%S)
MP4_PATH="${OUTPUT_DIR}/ga-mcp-full-oauth-demo-${STAMP}.mp4"
FFMPEG_LOG="${OUTPUT_DIR}/ga-mcp-full-oauth-demo-${STAMP}.ffmpeg.log"

cat <<INTRO

╭───────────────────────────────────────────────────────────────────╮
│  ga-mcp-full OAuth verification demo recorder                     │
╰───────────────────────────────────────────────────────────────────╯

This script will:
  1. Clear any cached ga-mcp-full OAuth credentials
  2. Start an ffmpeg screen recording (full display, no time cap)
  3. Show the consent-screen checklist, then PAUSE for you to read it
  4. Run \`ga-mcp-full auth login\` - your browser will open
  5. PAUSE while you expand the scope list, confirm the language is
     English, and grant consent
  6. Run a READ call (run_report) that needs analytics.readonly
  7. Run a WRITE call (create + archive a custom dimension) that can
     ONLY succeed with the analytics.edit scope
  8. Drive a real MCP client (\`claude -p\`) against the same scopes, so
     the video shows the product surface and not just a script, then
     archive anything the model left behind
  9. Stop recording (signals ffmpeg to flush the MP4)

The ONLY thing you have to do on camera is the consent screen at step 5.
Everything else, including the MCP client demo, runs unattended.

What Google wants to see in the finished video:
  • The "ga-mcp-full" OAuth client name in the consent screen
  • Both scopes being granted: analytics.readonly + analytics.edit
  • Each scope actually being used:
      - analytics.readonly → a run_report READ that returns real GA4
        data (analytics.edit alone cannot call the Data API)
      - analytics.edit → a create + archive WRITE on a throwaway custom
        dimension (analytics.readonly cannot do this)
    One read + one write proves the two-scope set is minimal.

Required env var:
  GA_DEMO_PROPERTY_ID — a GA4 property ID you own and can safely
                       create+archive a test custom dimension on.
                       Example:  export GA_DEMO_PROPERTY_ID=123456789

After the recording, upload the MP4 to YouTube (Unlisted is fine),
then paste the URL into the "YouTube link" field at:
  https://console.cloud.google.com/auth/scopes?project=ga-mcp-full-260416

Detected screen capture device index: ${SCREEN_IDX}

Press Enter to begin (or Ctrl-C to cancel).
INTRO
read -r

# Step 1: clear creds so the OAuth browser flow triggers
if [ -f "${HOME}/.config/ga-mcp/credentials.json" ]; then
  echo ""
  echo "[prep] clearing cached credentials..."
  ga-mcp-full auth logout >/dev/null 2>&1 || true
fi

echo ""
echo "[prep] starting ffmpeg screen recording (full screen, no cap)..."
echo "[prep] recording will save to: ${MP4_PATH}"
echo ""

# Step 2: start ffmpeg screen recording in background.
# avfoundation input "<screen_idx>:none" means video-only (no audio).
# -framerate 24 keeps file size sane while still smooth enough for a
# terminal demo. -pix_fmt yuv420p is required for QuickTime / YouTube
# compatibility. -movflags +faststart puts the moov atom at the front
# so the upload streams while still loading.
# stdin must come from /dev/null or ffmpeg interprets terminal input as
# 'q' to quit.
ffmpeg -hide_banner -loglevel error -y \
  -f avfoundation -framerate 24 -capture_cursor 1 -i "${SCREEN_IDX}:none" \
  -c:v libx264 -preset veryfast -crf 23 \
  -pix_fmt yuv420p -movflags +faststart \
  "${MP4_PATH}" \
  </dev/null >"${FFMPEG_LOG}" 2>&1 &
FFMPEG_PID=$!

# Give ffmpeg ~2s to initialize before the narration starts. If it
# died (permissions, bad device), bail loudly.
sleep 2
if ! kill -0 "${FFMPEG_PID}" 2>/dev/null; then
  echo "[error] ffmpeg exited during startup. Log:" >&2
  sed 's/^/  | /' "${FFMPEG_LOG}" >&2 2>/dev/null || echo "  (log missing)" >&2
  exit 2
fi

# Step 3: the narrated demo
clear
cat <<'DEMO'
╭──────────────────────────────────────────────────────────╮
│  ga-mcp-full  ·  OAuth consent + both scopes in use      │
│  analytics.readonly  +  analytics.edit                   │
╰──────────────────────────────────────────────────────────╯

DEMO
sleep 1

# Google's reviewers rejected two earlier submissions for exactly the
# two things below, so they are prompted on-screen rather than left to
# the operator's memory:
#   Apr 22: "Click '# services' to reveal the scopes your application is
#            requesting from your users."
#   Jun 16: "Please ensure the language setting on the bottom-left corner
#            of the consent screen is toggled to 'English.'"
cat <<'CONSENT'
  On the Google consent screen that is about to open, do ALL of these
  before clicking Continue, slowly enough to be readable on video:

    1. Confirm the bottom-left language selector reads "English".
       If it does not, switch it before going further.
    2. Click the "ga-mcp-full wants access to your Google Account"
       services/permissions disclosure (shown as "N services" or an
       expand arrow) so the FULL scope list is visible on screen.
    3. Leave the expanded scope list on screen for ~3 seconds so both
       analytics.readonly and analytics.edit are legible.
    4. Then grant consent.

CONSENT
read -r -p "  Press Enter when you have read the above to open the consent screen. "
echo ""

echo "$ ga-mcp-full auth login"
sleep 1

# This blocks until the user completes the OAuth browser flow.
# Google's consent screen will be visible on-screen during this pause.
ga-mcp-full auth login

echo ""
sleep 1
echo "$ ga-mcp-full auth status"
ga-mcp-full auth status
echo ""
sleep 2

echo "$ # tool call 1/2: READ operation that requires analytics.readonly"
echo "$ # (analytics.edit alone CANNOT call the GA4 Data API)"
echo "$ python3 -c 'run_report(sessions by date, last 7 days)'"
sleep 1

# READ demo: run_report exercises the analytics.readonly scope and
# returns real data, which reads as genuine app functionality to the
# reviewer. stderr is kept separate (see the WRITE block below for why).
GA_DEMO_PROPERTY_ID="${GA_DEMO_PROPERTY_ID}" python3 - <<'PY'
import asyncio
import os
from ga_mcp.tools.reporting.core import run_report

PROPERTY_ID = os.environ["GA_DEMO_PROPERTY_ID"]

async def main():
    print(f"  [read]      run_report on property {PROPERTY_ID} "
          f"(sessions by date, last 7 days)...")
    result = await run_report(
        property_id=PROPERTY_ID,
        date_ranges=[{"start_date": "7daysAgo", "end_date": "today"}],
        dimensions=["date"],
        metrics=["sessions"],
    )
    rows = result.get("rows", []) if isinstance(result, dict) else []
    print(f"  [ok]        run_report returned {len(rows)} row(s) of GA4 data")
    for row in rows[:7]:
        dims = [d.get("value") for d in row.get("dimension_values", [])]
        mets = [m.get("value") for m in row.get("metric_values", [])]
        print(f"              date={dims} sessions={mets}")
    print(f"\n  [scope: analytics.readonly · Data API run_report]")

asyncio.run(main())
PY

echo ""
sleep 2

echo "$ # tool call 2/2: WRITE operation that requires analytics.edit"
echo "$ # (analytics.readonly cannot do this — proves the scope is minimal)"
echo "$ python3 -c 'create_custom_dimension(...) ; archive_custom_dimension(...)'"
sleep 1

# stderr is intentionally NOT merged into stdout — if the Python block
# fails, set -e + pipefail will surface the error without it being
# silently swallowed by a `head` truncation. Keep stdout (the narrated
# success path) at full length.
GA_DEMO_PROPERTY_ID="${GA_DEMO_PROPERTY_ID}" python3 - <<'PY'
import asyncio
import os
from ga_mcp.tools.admin.custom_definitions import (
    create_custom_dimension,
    archive_custom_dimension,
)

PROPERTY_ID = os.environ["GA_DEMO_PROPERTY_ID"]
PARAM = "oauth_verify_demo"

async def main():
    print(f"  [write 1/2] create_custom_dimension on property {PROPERTY_ID}...")
    created = await create_custom_dimension(
        property_id=PROPERTY_ID,
        parameter_name=PARAM,
        display_name="OAuth verify demo",
        scope="EVENT",
        description="Throwaway dimension created during OAuth verification demo.",
    )
    resource_name = created["name"]
    dim_id = resource_name.split("/")[-1]
    print(f"  [ok]        created: {resource_name}")

    print(f"  [write 2/2] archive_custom_dimension to clean up...")
    await archive_custom_dimension(
        property_id=PROPERTY_ID,
        custom_dimension_id=dim_id,
    )
    print(f"  [ok]        archived: {resource_name}")
    print(f"\n  [scope: analytics.edit · 1 dimension created + archived]")
    print(f"  [analytics.readonly CANNOT perform either of these calls]")

asyncio.run(main())
PY

echo ""
echo "$ # analytics.edit is the minimum scope that supports the admin write API"
sleep 2

# Google (Jun 16) asked for "the app functionalities that utilize the
# requested OAuth scopes" and "all points of integration with the Google
# API". The calls above exercise both scopes, but they run as a script
# against package internals, which a reviewer can fairly read as a test
# harness rather than as the product. The real surface is an MCP client
# calling the tools over stdio, so drive an actual one here.
#
# `claude -p` on its own is NOT enough for this: its default output is
# only the final prose answer, so the tool call is invisible and a
# reviewer cannot tell that an OAuth-scoped API call happened at all.
# --output-format stream-json exposes the tool_use events, and the
# formatter below renders them as a readable transcript that names the
# MCP tool and its arguments on screen.
echo ""
cat <<'MCPHDR'
╭──────────────────────────────────────────────────────────╮
│  Same scopes, driven through the real product surface:   │
│  an MCP client calling ga-mcp-full over stdio            │
╰──────────────────────────────────────────────────────────╯
MCPHDR

# The server registers under different tool-name prefixes depending on
# whether it was picked up from this repo's .mcp.json (project scope) or
# from the installed plugin, and its tools are deferred, so ToolSearch
# has to be permitted too. Allow every form: a denied tool in -p mode
# degrades silently into prose with no tool call, which is precisely the
# failure this segment exists to avoid.
MCP_TOOLS="ToolSearch"
for _t in run_report create_custom_dimension archive_custom_dimension; do
  MCP_TOOLS="${MCP_TOOLS},mcp__ga-mcp-full__${_t},mcp__plugin_ga-mcp-full_ga-mcp-full__${_t}"
done

run_mcp_demo() {
  echo ""
  echo "$ claude -p \"$1\""
  echo ""
  # `claude` must not inherit the recorder's stdin, or it consumes the
  # keystrokes meant for this script.
  claude -p "$1" \
    --allowedTools "${MCP_TOOLS}" \
    --output-format stream-json --verbose \
    </dev/null 2>/dev/null \
    | python3 "${FMT}"
  echo ""
  sleep 2
}

# READ through the product: exercises analytics.readonly.
run_mcp_demo "Use ga-mcp-full to run a report of sessions by date for the last 7 days on property ${GA_DEMO_PROPERTY_ID}."

# WRITE through the product: exercises analytics.edit.
run_mcp_demo "Use ga-mcp-full to create a custom dimension on property ${GA_DEMO_PROPERTY_ID} with parameter name mcp_demo_scope, display name 'MCP demo scope', event scope, and then immediately archive it."

# The write above is driven by a model, so it is not guaranteed to have
# archived what it created. Sweep deterministically rather than leaving
# a stray dimension on a real property.
echo "$ # cleanup: archive any demo dimension left behind"
GA_DEMO_PROPERTY_ID="${GA_DEMO_PROPERTY_ID}" python3 - <<'PY'
import asyncio, os
from ga_mcp.tools.admin.custom_definitions import (
    list_custom_dimensions, archive_custom_dimension,
)

PROPERTY_ID = os.environ["GA_DEMO_PROPERTY_ID"]
DEMO_PARAMS = {"mcp_demo_scope", "oauth_verify_demo"}

async def main():
    dims = await list_custom_dimensions(property_id=PROPERTY_ID)
    stray = [d for d in dims if d.get("parameter_name") in DEMO_PARAMS]
    if not stray:
        print("  [ok]        no demo dimensions left on the property")
        return
    for d in stray:
        await archive_custom_dimension(
            property_id=PROPERTY_ID,
            custom_dimension_id=d["name"].split("/")[-1],
        )
        print(f"  [ok]        archived leftover: {d['parameter_name']}")

asyncio.run(main())
PY
echo ""

# Step 4: stop recording. SIGINT (not SIGTERM) lets ffmpeg flush the
# moov atom and write a playable MP4. SIGTERM mid-encode produces a
# truncated file that QuickTime won't open.
echo ""
echo "[done] stopping recording..."
kill -INT "$FFMPEG_PID" 2>/dev/null || true
wait "$FFMPEG_PID" 2>/dev/null || true

# Give the filesystem a beat to settle
sleep 1

if [ ! -f "${MP4_PATH}" ]; then
  echo "[error] recording file not found at ${MP4_PATH}" >&2
  echo "[error] ffmpeg log (${FFMPEG_LOG}):" >&2
  sed 's/^/  | /' "${FFMPEG_LOG}" >&2 2>/dev/null || echo "  (log missing)" >&2
  exit 2
fi

mp4_size=$(du -h "${MP4_PATH}" | awk '{print $1}')

cat <<OUT

╭───────────────────────────────────────────────────────────────────╮
│  done                                                             │
╰───────────────────────────────────────────────────────────────────╯

Output:
  ${MP4_PATH}  (${mp4_size})

Next steps:
  1. Review the MP4 — verify the consent screen + scope are clearly
     visible. Re-run this script if anything is off.
  2. Upload the MP4 to YouTube as Unlisted:
       https://www.youtube.com/upload
  3. Paste the YouTube URL into the Data Access form's "YouTube link"
     field at:
       https://console.cloud.google.com/auth/scopes?project=ga-mcp-full-260416
     Save.
  4. Return to the Verification Center and click "Prepare for
     verification" → "Confirm" to submit.
OUT
