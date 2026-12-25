#!/bin/zsh
set -euo pipefail

DIR="${0:A:h}"
REPO_ROOT="${DIR:h:h}"
BIN="$DIR/bin/weread-macos-ipad-ctl"
VERSION_FILE="${WEREAD_TEST_VERSION_FILE:-$REPO_ROOT/VERSION}"
SKILL_FILE="${WEREAD_TEST_SKILL_FILE:-$REPO_ROOT/SKILL.md}"
EXPECTED_VERSION="0.1.0"
TMP_DIR="$(mktemp -d /tmp/weread-ctl-test.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

PASS_COUNT=0

pass() {
  PASS_COUNT=$((PASS_COUNT + 1))
  echo "PASS [$1]"
}

fail() {
  echo "FAIL [$1]: $2" >&2
  exit 1
}

run_ctl() {
  local expected_rc="$1"
  local label="$2"
  shift 2

  local out=""
  local rc=0
  set +e
  out="$("$BIN" "$@" 2>"$TMP_DIR/stderr.txt")"
  rc=$?
  set -e

  if [[ "$rc" -ne "$expected_rc" ]]; then
    fail "${label}_exit_code" "expected exit $expected_rc, got $rc (stdout: $out | stderr: $(cat "$TMP_DIR/stderr.txt"))"
  fi

  local line_count
  line_count="$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
  if [[ -z "$out" || "$line_count" -ne 1 ]]; then
    fail "${label}_single_line" "expected single-line JSON output, got $line_count lines: $out"
  fi

  LAST_OUT="$out"
  pass "${label}_exit_${expected_rc}"
}

assert_json() {
  local json_str="$1"
  local py_expr="$2"
  local label="$3"

  if ! JSON_INPUT="$json_str" PY_EXPR="$py_expr" python3 -c '
import json, os
d = json.loads(os.environ["JSON_INPUT"])
expr = os.environ["PY_EXPR"]
assert eval(expr, {"__builtins__": {"len": len, "True": True, "False": False, "None": None}}, {"d": d}), f"Assertion failed for: {expr} | payload={d}"
' 2>"$TMP_DIR/py_err.txt"; then
    fail "$label" "$(cat "$TMP_DIR/py_err.txt") | raw=$json_str"
  fi
  pass "$label"
}

assert_png_created() {
  local file_path="$1"
  local label="$2"
  if [[ ! -s "$file_path" ]]; then
    fail "$label" "expected non-empty PNG file at $file_path"
  fi
  if ! python3 -c "
import sys
data = open(sys.argv[1], 'rb').read(4)
assert data == b'\x89PNG', f'Expected PNG magic header, got {data!r}'
" "$file_path" 2>/dev/null; then
    fail "$label" "file at $file_path does not start with PNG signature"
  fi
  pass "$label"
}

check_version_identity() {
  local version_path="$1"
  local skill_path="$2"
  local ctl_json="$3"
  local expected_ver="$4"

  VERSION_PATH="$version_path" SKILL_PATH="$skill_path" CTL_JSON="$ctl_json" EXPECTED_VER="$expected_ver" python3 -c '
import json, os, pathlib, re

ver_file = pathlib.Path(os.environ["VERSION_PATH"])
skill_file = pathlib.Path(os.environ["SKILL_PATH"])
ctl_payload = json.loads(os.environ["CTL_JSON"])
expected_ver = os.environ["EXPECTED_VER"]

assert ver_file.is_file(), f"Missing VERSION file: {ver_file}"
ver_text = ver_file.read_text(encoding="utf-8").strip()
assert ver_text and "\n" not in ver_text and "\r" not in ver_text, f"Invalid VERSION content: {ver_text!r}"
assert re.fullmatch(r"\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?", ver_text), f"Non-semver VERSION: {ver_text!r}"

assert skill_file.is_file(), f"Missing SKILL.md file: {skill_file}"
lines = skill_file.read_text(encoding="utf-8").replace("\r\n", "\n").split("\n")
assert lines and lines[0] == "---", "SKILL.md missing opening YAML frontmatter delimiter"
end_idx = None
for idx in range(1, len(lines)):
    if lines[idx] == "---":
        end_idx = idx
        break
assert end_idx is not None, "SKILL.md missing closing YAML frontmatter delimiter"

fm_versions = []
for line in lines[1:end_idx]:
    m = re.match(r"^version\s*:\s*(.*?)\s*$", line)
    if m:
        val = m.group(1)
        if len(val) >= 2 and val[0] == val[-1] and val[0] in ("\"", "\x27"):
            val = val[1:-1]
        fm_versions.append(val)

assert len(fm_versions) == 1, f"Expected exactly 1 frontmatter version entry, found {fm_versions!r}"
skill_ver = fm_versions[0]
assert skill_ver, "Empty frontmatter version in SKILL.md"

ctl_ver = ctl_payload.get("version")
assert isinstance(ctl_ver, str) and ctl_ver, f"Missing string version in ctl JSON: {ctl_payload!r}"

assert ver_text == ctl_ver, f"VERSION ({ver_text!r}) != ctl version ({ctl_ver!r})"
assert skill_ver == ctl_ver, f"SKILL.md frontmatter version ({skill_ver!r}) != ctl version ({ctl_ver!r})"
assert ver_text == skill_ver, f"VERSION ({ver_text!r}) != SKILL.md frontmatter version ({skill_ver!r})"
if expected_ver:
    assert ctl_ver == expected_ver, f"version ({ctl_ver!r}) != expected ({expected_ver!r})"
'
}

assert_version_identity() {
  local version_path="$1"
  local skill_path="$2"
  local ctl_json="$3"
  local expected_ver="$4"
  local label="$5"

  if ! check_version_identity "$version_path" "$skill_path" "$ctl_json" "$expected_ver" 2>"$TMP_DIR/ver_err.txt"; then
    fail "$label" "$(cat "$TMP_DIR/ver_err.txt")"
  fi
  pass "$label"
}

assert_version_drift_rejected() {
  local version_path="$1"
  local skill_path="$2"
  local ctl_json="$3"
  local label="$4"

  if check_version_identity "$version_path" "$skill_path" "$ctl_json" "" 2>"$TMP_DIR/ver_drift_err.txt"; then
    fail "$label" "expected version drift check to fail, but it succeeded"
  fi
  pass "$label"
}

if [[ ! -x "$BIN" ]]; then
  echo "FAIL [binary_exists]: $BIN not found or not executable" >&2
  exit 1
fi
pass "binary_exists"

# 1. Invalid usage cases (ERR_USAGE, exit 1)
run_ctl 1 "usage_no_args"
assert_json "$LAST_OUT" 'd["ok"] is False and d["adapter"] == "macos-ipad-app" and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_USAGE"' "usage_no_args_json"

run_ctl 1 "usage_unknown_subcommand" bogus
assert_json "$LAST_OUT" 'd["ok"] is False and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_USAGE"' "usage_unknown_subcommand_json"

run_ctl 1 "usage_capture_missing_path" capture
assert_json "$LAST_OUT" 'd["ok"] is False and d["error"]["code"] == "ERR_USAGE"' "usage_capture_missing_path_json"

run_ctl 1 "usage_next_missing_path" next
assert_json "$LAST_OUT" 'd["ok"] is False and d["error"]["code"] == "ERR_USAGE"' "usage_next_missing_path_json"

run_ctl 1 "usage_prev_missing_path" prev
assert_json "$LAST_OUT" 'd["ok"] is False and d["error"]["code"] == "ERR_USAGE"' "usage_prev_missing_path_json"

run_ctl 1 "usage_bad_window_id" capture "$TMP_DIR/u.png" --window-id notanumber
assert_json "$LAST_OUT" 'd["ok"] is False and d["error"]["code"] == "ERR_USAGE"' "usage_bad_window_id_json"

run_ctl 1 "usage_missing_window_id" capture "$TMP_DIR/u.png" --window-id
assert_json "$LAST_OUT" 'd["ok"] is False and d["error"]["code"] == "ERR_USAGE"' "usage_missing_window_id_json"

run_ctl 1 "usage_negative_wait_ms" next "$TMP_DIR/u.png" --wait-ms -10
assert_json "$LAST_OUT" 'd["ok"] is False and d["error"]["code"] == "ERR_USAGE"' "usage_negative_wait_ms_json"

run_ctl 1 "usage_bad_wait_ms" prev "$TMP_DIR/u.png" --wait-ms abc
assert_json "$LAST_OUT" 'd["ok"] is False and d["error"]["code"] == "ERR_USAGE"' "usage_bad_wait_ms_json"

run_ctl 1 "usage_missing_fixture_arg" status --fixture
assert_json "$LAST_OUT" 'd["ok"] is False and d["error"]["code"] == "ERR_USAGE"' "usage_missing_fixture_arg_json"

run_ctl 1 "usage_unknown_flag" status --bogus-flag
assert_json "$LAST_OUT" 'd["ok"] is False and d["error"]["code"] == "ERR_USAGE"' "usage_unknown_flag_json"

run_ctl 1 "usage_extra_positional_status" status extra_arg
assert_json "$LAST_OUT" 'd["ok"] is False and d["error"]["code"] == "ERR_USAGE"' "usage_extra_positional_status_json"

run_ctl 1 "usage_extra_positional_capture" capture "$TMP_DIR/a.png" "$TMP_DIR/b.png"
assert_json "$LAST_OUT" 'd["ok"] is False and d["error"]["code"] == "ERR_USAGE"' "usage_extra_positional_capture_json"

# 2. Invalid fixture cases (ERR_INVALID_FIXTURE, exit 2)
run_ctl 2 "fixture_missing_file" status --fixture "$TMP_DIR/does_not_exist.json"
assert_json "$LAST_OUT" 'd["ok"] is False and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_INVALID_FIXTURE"' "fixture_missing_file_json"

printf '%s\n' '{not valid json' > "$TMP_DIR/f_bad.json"
run_ctl 2 "fixture_malformed_json" status --fixture "$TMP_DIR/f_bad.json"
assert_json "$LAST_OUT" 'd["ok"] is False and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_INVALID_FIXTURE"' "fixture_malformed_json_payload"

# 3. Screen Recording permission denied (ERR_SCREEN_RECORDING_DENIED, exit 10)
cat > "$TMP_DIR/f_denied.json" <<'EOF'
{
  "screenRecording": false,
  "appRunning": true,
  "rawWindows": [
    {"windowId": 124922, "pid": 60942, "owner": "微信读书", "title": "微信读书", "onScreen": true, "layer": 0, "bounds": {"x": 352, "y": 83, "width": 1024, "height": 800}}
  ]
}
EOF
run_ctl 10 "screen_recording_denied" status --fixture "$TMP_DIR/f_denied.json"
assert_json "$LAST_OUT" 'd["ok"] is False and d["adapter"] == "macos-ipad-app" and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_SCREEN_RECORDING_DENIED"' "screen_recording_denied_json"

# 4. WeRead process not running (ERR_APP_NOT_RUNNING, exit 11)
cat > "$TMP_DIR/f_none.json" <<'EOF'
{
  "screenRecording": true,
  "appRunning": false,
  "rawWindows": [
    {"windowId": 50, "pid": 300, "owner": "Finder", "title": "Desktop", "onScreen": true, "layer": 0, "bounds": {"x": 0, "y": 0, "width": 1440, "height": 900}}
  ]
}
EOF
run_ctl 11 "app_not_running" status --fixture "$TMP_DIR/f_none.json"
assert_json "$LAST_OUT" 'd["ok"] is False and d["adapter"] == "macos-ipad-app" and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_APP_NOT_RUNNING"' "app_not_running_json"

# 5. Process running, but only minimized/offscreen, non-layer-0, or helper surfaces (1920x30, 1728x33, 500x500) -> ERR_WINDOW_NOT_ONSCREEN (exit 12)
cat > "$TMP_DIR/f_min.json" <<'EOF'
{
  "screenRecording": true,
  "appRunning": true,
  "rawWindows": [
    {"windowId": 101, "pid": 600, "owner": "微信读书", "title": "微信读书", "onScreen": false, "layer": 0, "bounds": {"x": 0, "y": 0, "width": 1024, "height": 800}},
    {"windowId": 102, "pid": 600, "owner": "微信读书", "title": "", "onScreen": true, "layer": 0, "bounds": {"x": 0, "y": 0, "width": 500, "height": 500}},
    {"windowId": 103, "pid": 600, "owner": "微信读书", "title": "", "onScreen": true, "layer": 0, "bounds": {"x": 0, "y": 0, "width": 1920, "height": 30}},
    {"windowId": 104, "pid": 600, "owner": "微信读书", "title": "", "onScreen": true, "layer": 0, "bounds": {"x": 0, "y": 0, "width": 1728, "height": 33}},
    {"windowId": 105, "pid": 600, "owner": "微信读书", "title": "", "onScreen": true, "layer": 1, "bounds": {"x": 0, "y": 0, "width": 1024, "height": 800}}
  ]
}
EOF
run_ctl 12 "minimized_or_helper_only" status --fixture "$TMP_DIR/f_min.json"
assert_json "$LAST_OUT" 'd["ok"] is False and d["version"] == "0.1.0" and d["pid"] == 600 and d["error"]["code"] == "ERR_WINDOW_NOT_ONSCREEN"' "minimized_or_helper_only_json"

# 6. Single valid on-screen reader window: status, capture, next, prev
cat > "$TMP_DIR/f_one.json" <<'EOF'
{
  "screenRecording": true,
  "appRunning": true,
  "rawWindows": [
    {"windowId": 124922, "pid": 60942, "owner": "微信读书", "title": "微信读书", "onScreen": true, "layer": 0, "bounds": {"x": 352, "y": 83, "width": 1024, "height": 800}},
    {"windowId": 124923, "pid": 60942, "owner": "微信读书", "title": "", "onScreen": false, "layer": 0, "bounds": {"x": 0, "y": 617, "width": 500, "height": 500}},
    {"windowId": 124924, "pid": 60942, "owner": "微信读书", "title": "", "onScreen": true, "layer": 0, "bounds": {"x": 0, "y": 0, "width": 1728, "height": 33}}
  ]
}
EOF
run_ctl 0 "single_window_status" status --fixture "$TMP_DIR/f_one.json"
assert_json "$LAST_OUT" 'd["ok"] is True and d["adapter"] == "macos-ipad-app" and d["version"] == "0.1.0" and d["pid"] == 60942 and d["windowCount"] == 1 and d["selectedWindowId"] == 124922 and d["windows"][0]["windowId"] == 124922 and d["action"] == "status"' "single_window_status_json"

CAP_PNG="$TMP_DIR/nested/cap.png"
run_ctl 0 "single_window_capture" capture "$CAP_PNG" --fixture "$TMP_DIR/f_one.json"
assert_json "$LAST_OUT" "d['ok'] is True and d['version'] == '0.1.0' and d['selectedWindowId'] == 124922 and d['screenshot'] == '$CAP_PNG' and d['action'] == 'capture'" "single_window_capture_json"
assert_png_created "$CAP_PNG" "single_window_capture_png"

NEXT_PNG="$TMP_DIR/next.png"
run_ctl 0 "single_window_next" next "$NEXT_PNG" --wait-ms 50 --fixture "$TMP_DIR/f_one.json"
assert_json "$LAST_OUT" "d['ok'] is True and d['version'] == '0.1.0' and d['selectedWindowId'] == 124922 and d['screenshot'] == '$NEXT_PNG' and d['action'] == 'next'" "single_window_next_json"
assert_png_created "$NEXT_PNG" "single_window_next_png"

PREV_PNG="$TMP_DIR/prev.png"
run_ctl 0 "single_window_prev" prev "$PREV_PNG" --wait-ms 0 --fixture "$TMP_DIR/f_one.json"
assert_json "$LAST_OUT" "d['ok'] is True and d['version'] == '0.1.0' and d['selectedWindowId'] == 124922 and d['screenshot'] == '$PREV_PNG' and d['action'] == 'prev'" "single_window_prev_json"
assert_png_created "$PREV_PNG" "single_window_prev_png"

# English owner "WeRead" and exact 550x450 minimum reader dimensions
cat > "$TMP_DIR/f_en_boundary.json" <<'EOF'
{
  "screenRecording": true,
  "appRunning": true,
  "rawWindows": [
    {"windowId": 3001, "pid": 7100, "owner": "WeRead", "title": "WeRead", "onScreen": true, "layer": 0, "bounds": {"x": 10, "y": 20, "width": 550, "height": 450}},
    {"windowId": 3002, "pid": 7100, "owner": "WeRead", "title": "TooNarrow", "onScreen": true, "layer": 0, "bounds": {"x": 10, "y": 20, "width": 549, "height": 450}},
    {"windowId": 3003, "pid": 7100, "owner": "WeRead", "title": "TooShort", "onScreen": true, "layer": 0, "bounds": {"x": 10, "y": 20, "width": 550, "height": 449}}
  ]
}
EOF
run_ctl 0 "english_owner_boundary_status" status --fixture "$TMP_DIR/f_en_boundary.json"
assert_json "$LAST_OUT" 'd["ok"] is True and d["windowCount"] == 1 and d["selectedWindowId"] == 3001' "english_owner_boundary_json"

# 7. Capture failure when output path is an existing directory (ERR_CAPTURE_FAILED, exit 4)
mkdir -p "$TMP_DIR/existing_dir"
run_ctl 4 "capture_into_directory_fails" capture "$TMP_DIR/existing_dir" --fixture "$TMP_DIR/f_one.json"
assert_json "$LAST_OUT" 'd["ok"] is False and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_CAPTURE_FAILED"' "capture_into_directory_fails_json"

# 8. Multi-window discovery & --window-id disambiguation
cat > "$TMP_DIR/f_multi.json" <<'EOF'
{
  "screenRecording": true,
  "appRunning": true,
  "rawWindows": [
    {"windowId": 2001, "pid": 60942, "owner": "微信读书", "title": "微信读书", "onScreen": true, "layer": 0, "bounds": {"x": 100, "y": 80, "width": 1024, "height": 800}},
    {"windowId": 2002, "pid": 60942, "owner": "微信读书", "title": "微信读书", "onScreen": true, "layer": 0, "bounds": {"x": 400, "y": 120, "width": 960, "height": 780}}
  ]
}
EOF

# status with multiple windows MUST succeed with ok:true, windowCount:2, selectedWindowId absent/null
run_ctl 0 "multi_window_status" status --fixture "$TMP_DIR/f_multi.json"
assert_json "$LAST_OUT" 'd["ok"] is True and d["version"] == "0.1.0" and d["windowCount"] == 2 and len(d["windows"]) == 2 and d.get("selectedWindowId") is None' "multi_window_status_json"

# capture / next / prev without --window-id MUST fail with ERR_MULTIPLE_WINDOWS (exit 14)
run_ctl 14 "multi_window_capture_no_wid" capture "$TMP_DIR/m_cap.png" --fixture "$TMP_DIR/f_multi.json"
assert_json "$LAST_OUT" 'd["ok"] is False and d["version"] == "0.1.0" and d["windowCount"] == 2 and d["error"]["code"] == "ERR_MULTIPLE_WINDOWS"' "multi_window_capture_no_wid_json"

run_ctl 14 "multi_window_next_no_wid" next "$TMP_DIR/m_next.png" --fixture "$TMP_DIR/f_multi.json"
assert_json "$LAST_OUT" 'd["ok"] is False and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_MULTIPLE_WINDOWS"' "multi_window_next_no_wid_json"

run_ctl 14 "multi_window_prev_no_wid" prev "$TMP_DIR/m_prev.png" --fixture "$TMP_DIR/f_multi.json"
assert_json "$LAST_OUT" 'd["ok"] is False and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_MULTIPLE_WINDOWS"' "multi_window_prev_no_wid_json"

# Unknown --window-id MUST fail with ERR_WINDOW_ID_NOT_FOUND (exit 13)
run_ctl 13 "multi_window_unknown_wid" capture "$TMP_DIR/m_bad.png" --window-id 9999 --fixture "$TMP_DIR/f_multi.json"
assert_json "$LAST_OUT" 'd["ok"] is False and d["version"] == "0.1.0" and d["windowCount"] == 2 and d["error"]["code"] == "ERR_WINDOW_ID_NOT_FOUND"' "multi_window_unknown_wid_json"

# Valid --window-id resolves cleanly for capture, next, and prev
M_CAP="$TMP_DIR/m_2002.png"
run_ctl 0 "multi_window_explicit_capture" capture "$M_CAP" --window-id 2002 --fixture "$TMP_DIR/f_multi.json"
assert_json "$LAST_OUT" "d['ok'] is True and d['version'] == '0.1.0' and d['windowCount'] == 2 and d['selectedWindowId'] == 2002 and d['screenshot'] == '$M_CAP' and d['action'] == 'capture'" "multi_window_explicit_capture_json"
assert_png_created "$M_CAP" "multi_window_explicit_capture_png"

M_NEXT="$TMP_DIR/m_2001_next.png"
run_ctl 0 "multi_window_explicit_next" next "$M_NEXT" --window-id 2001 --fixture "$TMP_DIR/f_multi.json"
assert_json "$LAST_OUT" "d['ok'] is True and d['selectedWindowId'] == 2001 and d['action'] == 'next'" "multi_window_explicit_next_json"
assert_png_created "$M_NEXT" "multi_window_explicit_next_png"

M_PREV="$TMP_DIR/m_2002_prev.png"
run_ctl 0 "multi_window_explicit_prev" prev "$M_PREV" --window-id 2002 --fixture "$TMP_DIR/f_multi.json"
assert_json "$LAST_OUT" "d['ok'] is True and d['selectedWindowId'] == 2002 and d['action'] == 'prev'" "multi_window_explicit_prev_json"
assert_png_created "$M_PREV" "multi_window_explicit_prev_png"

# ── 8. Edition isolation: coexist with future native macOS WeRead app ────────
cat > "$TMP_DIR/f_coexist_editions.json" <<'EOF'
{
  "screenRecording": true,
  "appRunning": false,
  "rawWindows": [
    {"windowId": 3001, "pid": 71001, "owner": "微信读书", "bundleKind": "macos-native", "title": "微信读书 Mac版", "onScreen": true, "layer": 0, "bounds": {"x": 50, "y": 50, "width": 1200, "height": 850}},
    {"windowId": 124922, "pid": 60942, "owner": "微信读书", "bundleKind": "ipad", "title": "微信读书", "onScreen": true, "layer": 0, "bounds": {"x": 352, "y": 83, "width": 1024, "height": 800}}
  ]
}
EOF
run_ctl 0 "coexist_editions_only_claims_ipad" status --fixture "$TMP_DIR/f_coexist_editions.json"
assert_json "$LAST_OUT" 'd["ok"] is True and d["windowCount"] == 1 and d["selectedWindowId"] == 124922 and d["pid"] == 60942' "coexist_editions_only_claims_ipad_json"

cat > "$TMP_DIR/f_only_native_mac.json" <<'EOF'
{
  "screenRecording": true,
  "appRunning": false,
  "rawWindows": [
    {"windowId": 3001, "pid": 71001, "owner": "微信读书", "bundleKind": "macos-native", "title": "微信读书 Mac版", "onScreen": true, "layer": 0, "bounds": {"x": 50, "y": 50, "width": 1200, "height": 850}}
  ]
}
EOF
run_ctl 11 "only_native_mac_ignored_by_ipad_ctl" status --fixture "$TMP_DIR/f_only_native_mac.json"
assert_json "$LAST_OUT" 'd["ok"] is False and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_APP_NOT_RUNNING"' "only_native_mac_ignored_by_ipad_ctl_json"

# ── 9. Versioning contract: standalone commands, cross-artifact identity, and boundary errors ──

# 9a. Standalone `version` and `--version` (without --fixture, TCC-independent inside sandbox)
run_ctl 0 "version_subcommand" version
VERSION_CMD_OUT="$LAST_OUT"
assert_json "$VERSION_CMD_OUT" 'd["ok"] is True and d["adapter"] == "macos-ipad-app" and d["version"] == "0.1.0" and d["action"] == "version" and d["windowCount"] == 0 and d["windows"] == [] and d.get("pid") is None and d.get("selectedWindowId") is None and d.get("screenshot") is None and d.get("error") is None' "version_subcommand_json"

run_ctl 0 "version_flag" --version
VERSION_FLAG_OUT="$LAST_OUT"
assert_json "$VERSION_FLAG_OUT" 'd["ok"] is True and d["adapter"] == "macos-ipad-app" and d["version"] == "0.1.0" and d["action"] == "version" and d["windowCount"] == 0 and d["windows"] == [] and d.get("pid") is None and d.get("selectedWindowId") is None and d.get("screenshot") is None and d.get("error") is None' "version_flag_json"

if ! V_A="$VERSION_CMD_OUT" V_B="$VERSION_FLAG_OUT" python3 -c 'import json, os; assert json.loads(os.environ["V_A"]) == json.loads(os.environ["V_B"])' 2>"$TMP_DIR/ver_eq_err.txt"; then
  fail "version_subcommand_equals_flag" "$(cat "$TMP_DIR/ver_eq_err.txt")"
fi
pass "version_subcommand_equals_flag"

# 9b. Cross-artifact version identity invariant (VERSION == SKILL.md frontmatter version == ctl version == 0.1.0)
assert_version_identity "$VERSION_FILE" "$SKILL_FILE" "$VERSION_CMD_OUT" "$EXPECTED_VERSION" "cross_artifact_version_identity"

# Self-verify drift detector with isolated $TMP_DIR mutations (never touches repo files)
printf '9.9.9\n' > "$TMP_DIR/VERSION_drift"
assert_version_drift_rejected "$TMP_DIR/VERSION_drift" "$SKILL_FILE" "$VERSION_CMD_OUT" "drift_rejected_when_VERSION_differs"

printf 'v0.1.0\n' > "$TMP_DIR/VERSION_vprefix"
assert_version_drift_rejected "$TMP_DIR/VERSION_vprefix" "$SKILL_FILE" "$VERSION_CMD_OUT" "drift_rejected_when_VERSION_has_v_prefix"

python3 -c '
import pathlib, re, sys
src = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
mut_drift = re.sub(r"(?m)^version:\s*\S+\s*$", "version: 9.9.9", src, count=1)
assert mut_drift != src, "Failed to produce drifted SKILL.md copy"
pathlib.Path(sys.argv[2]).write_text(mut_drift, encoding="utf-8")

mut_body_spoof = re.sub(r"(?m)^version:\s*\S+\n", "", src, count=1) + "\nversion: 0.1.0\n"
pathlib.Path(sys.argv[3]).write_text(mut_body_spoof, encoding="utf-8")
' "$SKILL_FILE" "$TMP_DIR/SKILL_drift.md" "$TMP_DIR/SKILL_body_spoof.md"

assert_version_drift_rejected "$VERSION_FILE" "$TMP_DIR/SKILL_drift.md" "$VERSION_CMD_OUT" "drift_rejected_when_SKILL_frontmatter_differs"
assert_version_drift_rejected "$VERSION_FILE" "$TMP_DIR/SKILL_body_spoof.md" "$VERSION_CMD_OUT" "drift_rejected_when_SKILL_frontmatter_missing_with_body_spoof"
assert_version_drift_rejected "$TMP_DIR/VERSION_drift" "$TMP_DIR/SKILL_drift.md" "$VERSION_CMD_OUT" "drift_rejected_when_docs_drift_from_binary"

# 9c. Boundary / error paths on `version` and `--version` (ERR_USAGE, exit 1, still carries version 0.1.0)
run_ctl 1 "usage_version_extra_positional" version extra
assert_json "$LAST_OUT" 'd["ok"] is False and d["adapter"] == "macos-ipad-app" and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_USAGE"' "usage_version_extra_positional_json"

run_ctl 1 "usage_version_flag_extra_positional" --version extra
assert_json "$LAST_OUT" 'd["ok"] is False and d["adapter"] == "macos-ipad-app" and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_USAGE"' "usage_version_flag_extra_positional_json"

run_ctl 1 "usage_version_flag_with_window_id" --version --window-id 123
assert_json "$LAST_OUT" 'd["ok"] is False and d["adapter"] == "macos-ipad-app" and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_USAGE"' "usage_version_flag_with_window_id_json"

run_ctl 1 "usage_version_with_window_id" version --window-id 123
assert_json "$LAST_OUT" 'd["ok"] is False and d["adapter"] == "macos-ipad-app" and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_USAGE"' "usage_version_with_window_id_json"

run_ctl 1 "usage_version_with_fixture" version --fixture "$TMP_DIR/f_one.json"
assert_json "$LAST_OUT" 'd["ok"] is False and d["adapter"] == "macos-ipad-app" and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_USAGE"' "usage_version_with_fixture_json"

run_ctl 1 "usage_version_flag_with_fixture" --version --fixture "$TMP_DIR/f_one.json"
assert_json "$LAST_OUT" 'd["ok"] is False and d["adapter"] == "macos-ipad-app" and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_USAGE"' "usage_version_flag_with_fixture_json"

run_ctl 1 "usage_version_with_wait_ms" version --wait-ms 50
assert_json "$LAST_OUT" 'd["ok"] is False and d["adapter"] == "macos-ipad-app" and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_USAGE"' "usage_version_with_wait_ms_json"

run_ctl 1 "usage_version_flag_with_unknown_opt" --version --bogus-flag
assert_json "$LAST_OUT" 'd["ok"] is False and d["adapter"] == "macos-ipad-app" and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_USAGE"' "usage_version_flag_with_unknown_opt_json"

run_ctl 1 "usage_status_with_version_flag" status --version
assert_json "$LAST_OUT" 'd["ok"] is False and d["adapter"] == "macos-ipad-app" and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_USAGE"' "usage_status_with_version_flag_json"

run_ctl 1 "usage_leading_opt_before_version_flag" --window-id 123 --version
assert_json "$LAST_OUT" 'd["ok"] is False and d["adapter"] == "macos-ipad-app" and d["version"] == "0.1.0" and d["error"]["code"] == "ERR_USAGE"' "usage_leading_opt_before_version_flag_json"

echo "ALL CONTRACT TESTS PASSED ($PASS_COUNT assertions)"
