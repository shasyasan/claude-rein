# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034  # selftest state is shared across sections (the caller selftest()'s locals, and the ST_* globals)
# The caller's extra launch arguments (config `successor_args_path`): where they land in the
# launch, that they are read again at every launch, every way the file can be unusable stopping
# the launch, their values never reaching a record, and rein's own hooks being carried in the
# launch settings for a successor that won't read the user settings layer.
# Variables are shared with the caller selftest()'s locals through dynamic scope. Declaring a
# local inside a section would hide it from later sections, so this section file declares none.
# Not an executable script, so it carries no execute bit (outside the --selftest convention).

# The hooks the launch settings are expected to carry: the plugin's registry with the root
# placeholder replaced, read here from the registry itself (a hand-written copy would stay green
# while the registry grew an event the launch no longer carries). Replaced only inside each
# command -- the launch side replaces it in every string, so a placeholder turning up anywhere
# else would make the two disagree and fail loud here.
st_sa_expected_plugin_hooks() {
  # shellcheck disable=SC2016  # jq program body (do not let the shell expand it)
  jq -c --arg root "$REIN_BIN_ROOT" '
    .hooks | with_entries(.value |= map(.hooks |= map(.command |= (split("${CLAUDE_PLUGIN_ROOT}") | join($root)))))' \
    "$REIN_BIN_ROOT/hooks/hooks.json"
}

# Writes `successor_args_path=<file>` into the case's user config and the file's content.
st_sa_write_args() {
  sa_args_file="$ST_CWD/successor-args.json"
  printf '%s\n' "$1" >"$sa_args_file"
  printf 'successor_args_path=%s\n' "$sa_args_file" >"$ST_USER_CONFIG"
}

# A refused launch: no successor launched, the round fails, and the reason names the check and
# the path -- while the values in the file appear in none of the places a reason lands (stderr,
# the handover log, the watcher log, the notification).
st_sa_expect_refused() {
  local name="$1" needle="$2" secret="${3:-}" where
  if [ "$(rein_st_count_sub "$ST_LOG" "--bg")" -ne 0 ]; then
    st_fail "${name}: never launches" "claude --bg was called: $(cat "$ST_LOG")"
    return
  fi
  if [ "$ST_STATUS" -eq 0 ]; then
    st_fail "${name}: the round fails" "exit=0 out=${ST_OUT}"
    return
  fi
  if st_log_has '"event":"failed"' && st_log_has "$needle" && st_log_has "$sa_args_file"; then
    st_ok
  else
    st_fail "${name}: records the failed check and the path" "$(cat "$ST_RECORDS/$REIN_LOG_BASENAME" 2>/dev/null)"
  fi
  st_expect_notify "${name}: notifies the reason" "rein: handover failed" "$needle" && st_ok
  # A file that never existed holds no values to leak, so that case checks nothing further.
  [ -n "$secret" ] || return
  for where in "$ST_RECORDS/$REIN_LOG_BASENAME" "$ST_RECORDS/$REIN_WATCHER_LOG_BASENAME" "$ST_NOTIFY"; do
    case "$(cat "$where" 2>/dev/null)" in
      *"$secret"*) st_fail "${name}: never records a value from the file" "$where: $(cat "$where")" ;;
      *) st_ok ;;
    esac
  done
  case "$ST_OUT" in
    *"$secret"*) st_fail "${name}: never prints a value from the file" "$ST_OUT" ;;
    *) st_ok ;;
  esac
}

st_section_successor_args() {
  # A lineage that sets no successor_args_path launches exactly as before: rein's own arguments,
  # then the kickoff -- nothing in between -- and launch settings without any hooks of rein's.
  case_dir="$tmp/sa-unset"
  st_setup_case "$case_dir"
  rein_st_write_marker "$ST_RUNTIME/$REIN_MARKER_BASENAME" "pred-1" "$(rein_iso_now)" "$ST_HANDOFF" "$ST_CWD"
  ST_EXIT_AFTER_POLLS=2
  st_run_watcher
  unset ST_EXIT_AFTER_POLLS
  if st_expect_status "a handover with no successor_args_path goes through" 0; then
    bg_call="$(rein_st_call_index "$ST_LOG" "--bg")"
    if [ "$(rein_st_call_argc "$ST_LOG" "$bg_call")" -eq "$ST_BG_ARGC_BASE" ] &&
      [ "$(rein_st_call_arg "$ST_LOG" "$bg_call" 2)" = "--name" ] &&
      [ "$(rein_st_call_arg "$ST_LOG" "$bg_call" 3)" = "${ST_CWD##*/}-rein-g1" ] &&
      [ "$(rein_st_call_arg "$ST_LOG" "$bg_call" 4)" = "--settings" ]; then
      case "$(rein_st_call_arg "$ST_LOG" "$bg_call" 6)" in
        "You are taking over"*) st_ok ;;
        *) st_fail "with no successor_args_path the kickoff directly follows rein's arguments" "$(cat "$ST_LOG")" ;;
      esac
    else
      st_fail "with no successor_args_path the launch arguments are rein's own" "$(cat "$ST_LOG")"
    fi
    if jq -e 'has("hooks") | not' "$ST_LOG.settings" >/dev/null 2>&1; then
      st_ok
    else
      st_fail "with no successor_args_path the launch settings carry no hooks" "$(cat "$ST_LOG.settings" 2>/dev/null)"
    fi
  fi

  # The caller's arguments go after rein's own and before the kickoff, value for value (a
  # multi-line value stays one argument), and a successor told to skip the user settings layer
  # gets rein's hooks in its launch settings -- every event the plugin registers, with the root
  # filled in, appended after the caller's own hooks for the same event.
  case_dir="$tmp/sa-bundle"
  st_setup_case "$case_dir"
  st_sa_write_args "$(jq -nc --arg mcp "$ST_CWD/mcp.json" \
    '["--setting-sources", "", "--mcp-config", $mcp, "--strict-mcp-config", "--append-system-prompt", "first line\nsecond line"]')"
  rein_st_write_marker "$ST_RUNTIME/$REIN_MARKER_BASENAME" "pred-1" "$(rein_iso_now)" "$ST_HANDOFF" "$ST_CWD"
  ST_ARGS=(--settings '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"caller-stop"}]}]},"env":{"USER_KEY":"user-value"}}')
  ST_EXIT_AFTER_POLLS=2
  st_run_watcher
  unset ST_ARGS ST_EXIT_AFTER_POLLS
  if st_expect_status "a handover with successor_args_path goes through" 0; then
    bg_call="$(rein_st_call_index "$ST_LOG" "--bg")"
    sa_got="$(awk -F"$REIN_ST_US" -v n="$bg_call" 'NR == n { for (i = 7; i <= 13; i++) printf "%s|", $i }' "$ST_LOG")"
    sa_want="--setting-sources||--mcp-config|$ST_CWD/mcp.json|--strict-mcp-config|--append-system-prompt|first line${REIN_ST_RS}second line|"
    if [ "$(rein_st_call_argc "$ST_LOG" "$bg_call")" -eq "$((ST_BG_ARGC_BASE + 7))" ] &&
      [ "$(rein_st_call_arg "$ST_LOG" "$bg_call" 4)" = "--settings" ] &&
      [ "$sa_got" = "$sa_want" ]; then
      st_ok
    else
      st_fail "places the caller's arguments after rein's own" "want=[${sa_want}] log=$(cat "$ST_LOG")"
    fi
    case "$(rein_st_call_arg "$ST_LOG" "$bg_call" "$((ST_BG_ARGC_BASE + 7))")" in
      "You are taking over"*) st_ok ;;
      *) st_fail "the kickoff stays the last argument after the caller's arguments" "$(cat "$ST_LOG")" ;;
    esac
    sa_plugin="$(st_sa_expected_plugin_hooks)"
    if [ -n "$sa_plugin" ] && jq -e --argjson plugin "$sa_plugin" '
        . as $s
        | ($s.hooks | keys) == ($plugin | keys)
        and $s.hooks.Stop == ([{"hooks": [{"type": "command", "command": "caller-stop"}]}] + $plugin.Stop)
        and all($plugin | to_entries[] | select(.key != "Stop"); $s.hooks[.key] == .value)
        and $s.env.USER_KEY == "user-value"' "$ST_LOG.settings" >/dev/null 2>&1; then
      st_ok
    else
      st_fail "carries every event of the plugin's hooks, after the caller's own" \
        "plugin=${sa_plugin} settings=$(cat "$ST_LOG.settings" 2>/dev/null)"
    fi
    # The commands keep the plugin's own shape: the launcher inside this repository, quoted, with
    # its event argument -- the same calling path (and so the same protocol check) the plugin's
    # hooks take. No placeholder is left for a shell to expand to nothing.
    if jq -e --arg launcher "\"$REIN_BIN_ROOT/hooks/rein-hook-launcher.sh\" " '
        [.hooks[][] | .hooks[] | .command | select(. != "caller-stop")] as $c
        | ($c | length) > 0 and all($c[]; startswith($launcher) and (contains("CLAUDE_PLUGIN_ROOT") | not))' \
      "$ST_LOG.settings" >/dev/null 2>&1 && [ -x "$REIN_BIN_ROOT/hooks/rein-hook-launcher.sh" ]; then
      st_ok
    else
      st_fail "rein's hooks call the plugin's launcher by absolute path" "$(cat "$ST_LOG.settings" 2>/dev/null)"
    fi
    for sa_where in "$ST_RECORDS/$REIN_LOG_BASENAME" "$ST_RECORDS/$REIN_WATCHER_LOG_BASENAME"; do
      case "$(cat "$sa_where" 2>/dev/null)" in
        *"first line"* | *"--strict-mcp-config"*)
          st_fail "never records the caller's arguments" "$sa_where: $(cat "$sa_where")"
          ;;
        *) st_ok ;;
      esac
    done
  fi

  # The file is read again at every launch: the caller rewrites it between handovers and the next
  # successor gets the new content (the second generation of the same lineage). With no
  # `--setting-sources` any more, rein's hooks are no longer carried either.
  printf '%s\n' '["--strict-mcp-config"]' >"$sa_args_file"
  rein_st_write_marker "$ST_RUNTIME/$REIN_MARKER_BASENAME" "succ-1" "$(rein_iso_now)" "$ST_HANDOFF" "$ST_CWD"
  rein_st_write_agents "$ST_AGENTS" "$ST_CWD" "succ-1"
  : >"$ST_LOG"
  rm -f "$ST_LOG.settings" "$ST_LOG.agents"
  ST_EXIT_AFTER_POLLS=2
  ST_PRED_ID="succ-1"
  ST_SUCC_ID="succ-2"
  st_run_watcher
  unset ST_EXIT_AFTER_POLLS ST_PRED_ID ST_SUCC_ID
  if st_expect_status "the second generation launches with the rewritten arguments" 0; then
    bg_call="$(rein_st_call_index "$ST_LOG" "--bg")"
    if [ "$(rein_st_call_argc "$ST_LOG" "$bg_call")" -eq "$((ST_BG_ARGC_BASE + 1))" ] &&
      [ "$(rein_st_call_arg "$ST_LOG" "$bg_call" 6)" = "--strict-mcp-config" ]; then
      st_ok
    else
      st_fail "reads successor_args_path again at the next launch" "$(cat "$ST_LOG")"
    fi
    if jq -e 'has("hooks") | not' "$ST_LOG.settings" >/dev/null 2>&1; then
      st_ok
    else
      st_fail "carries no hooks once the arguments no longer skip the user layer" "$(cat "$ST_LOG.settings" 2>/dev/null)"
    fi
  fi
  : >"$ST_USER_CONFIG"

  # A successor that does read the user settings layer gets the plugin's hooks from the plugin,
  # so carrying them too would fire every hook twice.
  case_dir="$tmp/sa-user-layer"
  st_setup_case "$case_dir"
  st_sa_write_args '["--setting-sources", "project, user"]'
  rein_st_write_marker "$ST_RUNTIME/$REIN_MARKER_BASENAME" "pred-1" "$(rein_iso_now)" "$ST_HANDOFF" "$ST_CWD"
  ST_EXIT_AFTER_POLLS=2
  st_run_watcher
  unset ST_EXIT_AFTER_POLLS
  : >"$ST_USER_CONFIG"
  if st_expect_status "a handover whose arguments keep the user layer goes through" 0; then
    if jq -e 'has("hooks") | not' "$ST_LOG.settings" >/dev/null 2>&1; then
      st_ok
    else
      st_fail "never carries rein's hooks for a successor that reads the user layer" "$(cat "$ST_LOG.settings" 2>/dev/null)"
    fi
  fi

  # The first generation goes through the same launch: `--bootstrap` passes the caller's arguments
  # and carries rein's hooks the same way.
  case_dir="$tmp/sa-bootstrap"
  st_setup_case "$case_dir"
  printf 'handoff fixture\n' >"$ST_RECORDS/$REIN_HANDOFF_BASENAME"
  st_sa_write_args '["--setting-sources=", "--strict-mcp-config"]'
  ST_MODE_ARGS=(--bootstrap --once)
  st_run_watcher
  ST_MODE_ARGS=(--once)
  : >"$ST_USER_CONFIG"
  if st_expect_status "bootstrap with successor_args_path launches a first generation" 0; then
    bg_call="$(rein_st_call_index "$ST_LOG" "--bg")"
    if [ "$(rein_st_call_argc "$ST_LOG" "$bg_call")" -eq "$((ST_BG_ARGC_BASE + 2))" ] &&
      [ "$(rein_st_call_arg "$ST_LOG" "$bg_call" 6)" = "--setting-sources=" ] &&
      [ "$(rein_st_call_arg "$ST_LOG" "$bg_call" 7)" = "--strict-mcp-config" ]; then
      st_ok
    else
      st_fail "bootstrap passes the caller's arguments" "$(cat "$ST_LOG")"
    fi
    if jq -e '(.hooks | type) == "object" and (.hooks.SessionStart | length) > 0' "$ST_LOG.settings" >/dev/null 2>&1; then
      st_ok
    else
      st_fail "bootstrap carries rein's hooks for a first generation that skips the user layer" "$(cat "$ST_LOG.settings" 2>/dev/null)"
    fi
  fi

  # Every way the file can be unusable stops the launch, naming the check and the path only.
  case_dir="$tmp/sa-missing"
  st_setup_case "$case_dir"
  sa_args_file="$ST_CWD/successor-args.json"
  printf 'successor_args_path=%s\n' "$sa_args_file" >"$ST_USER_CONFIG"
  rein_st_write_marker "$ST_RUNTIME/$REIN_MARKER_BASENAME" "pred-1" "$(rein_iso_now)" "$ST_HANDOFF" "$ST_CWD"
  st_run_watcher
  st_sa_expect_refused "a missing successor arguments file" "does not exist"

  case_dir="$tmp/sa-not-array"
  st_setup_case "$case_dir"
  st_sa_write_args '{"--append-system-prompt": "sa-secret-object"}'
  rein_st_write_marker "$ST_RUNTIME/$REIN_MARKER_BASENAME" "pred-1" "$(rein_iso_now)" "$ST_HANDOFF" "$ST_CWD"
  st_run_watcher
  st_sa_expect_refused "a successor arguments file that is not an array" "is not a JSON array of strings" "sa-secret-object"

  case_dir="$tmp/sa-not-strings"
  st_setup_case "$case_dir"
  st_sa_write_args '["sa-secret-before-number", 1]'
  rein_st_write_marker "$ST_RUNTIME/$REIN_MARKER_BASENAME" "pred-1" "$(rein_iso_now)" "$ST_HANDOFF" "$ST_CWD"
  st_run_watcher
  st_sa_expect_refused "a successor arguments array holding a non-string" "is not a JSON array of strings" "sa-secret-before-number"

  # A second `--settings` would drop the managed marker (the later one wins outright), so it is
  # refused rather than merged; the reason names the flag, not the value after it.
  case_dir="$tmp/sa-rein-flag"
  st_setup_case "$case_dir"
  st_sa_write_args '["--settings", "sa-secret-settings-value"]'
  rein_st_write_marker "$ST_RUNTIME/$REIN_MARKER_BASENAME" "pred-1" "$(rein_iso_now)" "$ST_HANDOFF" "$ST_CWD"
  st_run_watcher
  st_sa_expect_refused "a successor arguments file holding --settings" "holds --settings" "sa-secret-settings-value"

  # The attached short form carries its value in the same element; the reason names the
  # canonical flag only.
  case_dir="$tmp/sa-rein-flag-short"
  st_setup_case "$case_dir"
  st_sa_write_args '["-nsa-secret-short-name"]'
  rein_st_write_marker "$ST_RUNTIME/$REIN_MARKER_BASENAME" "pred-1" "$(rein_iso_now)" "$ST_HANDOFF" "$ST_CWD"
  st_run_watcher
  st_sa_expect_refused "a successor arguments file holding -n<name>" "holds --name" "sa-secret-short-name"

  case_dir="$tmp/sa-sources-no-value"
  st_setup_case "$case_dir"
  st_sa_write_args '["sa-secret-leading", "--setting-sources"]'
  rein_st_write_marker "$ST_RUNTIME/$REIN_MARKER_BASENAME" "pred-1" "$(rein_iso_now)" "$ST_HANDOFF" "$ST_CWD"
  st_run_watcher
  st_sa_expect_refused "a trailing --setting-sources with no value" "ends with --setting-sources and no value" "sa-secret-leading"

  # When `claude --bg` fails echoing what it was given, the reason carries that output -- with
  # every one of the caller's values masked: each line of a value that spans lines (the echo
  # reaches the reason with its newlines folded, so only the lines still match), a value long
  # enough that the reason's length cap cuts it (masking after the cut would leave its first part),
  # and a value that another value contains (masking the shorter one first would break the longer
  # one's match and leave its rest).
  case_dir="$tmp/sa-redact"
  st_setup_case "$case_dir"
  sa_long="sa-secret-three-$(printf '%0250d' 0)"
  st_sa_write_args "$(jq -nc --arg long "$sa_long" '[$long, "sa-secret-ab", "sa-secret-ab-sa-secret-tail", "--append-system-prompt", "sa-secret-one\nsa-secret-two"]')"
  rein_st_write_marker "$ST_RUNTIME/$REIN_MARKER_BASENAME" "pred-1" "$(rein_iso_now)" "$ST_HANDOFF" "$ST_CWD"
  ST_BG_FAIL_ECHO_ARGS=1
  st_run_watcher
  unset ST_BG_FAIL_ECHO_ARGS
  : >"$ST_USER_CONFIG"
  # A fixed-string match: the masks are `*`, which a pattern would read as repetition.
  if st_log_has '"event":"failed"' &&
    grep -qF 'fake bg boom *** *** *** *** *** ***' "$ST_RECORDS/$REIN_LOG_BASENAME" 2>/dev/null; then
    st_ok
  else
    st_fail "records the failed launch with the CLI's output" "$(cat "$ST_RECORDS/$REIN_LOG_BASENAME" 2>/dev/null)"
  fi
  for sa_where in "$ST_RECORDS/$REIN_LOG_BASENAME" "$ST_RECORDS/$REIN_WATCHER_LOG_BASENAME" "$ST_NOTIFY"; do
    case "$(cat "$sa_where" 2>/dev/null)" in
      *sa-secret*) st_fail "masks the caller's arguments in the CLI's echoed output" "$sa_where: $(cat "$sa_where")" ;;
      *) st_ok ;;
    esac
  done
}
