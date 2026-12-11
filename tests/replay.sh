#!/usr/bin/env bash
# The scenario-toolkit proof, headless, from a clean checkout: records every scenario in scenarios/builtin, one per
# process, then
#   1. checks what each recording did (gems, deaths, jumps, slimes) against the table below, so a scenario that stopped
#      collecting or stopped dying fails here and not silently;
#   2. verifies each tape in a fresh child process (the toolkit's `verify` verb): every checkpoint equal;
#   3. replays all eight tapes in one process, forward and reversed: chained equals fresh;
#   4. the negative control: gravity moved by one part in a thousand, and `verify` must fail and name the first field.
# Exit 0 only when all of it holds. Scratch output goes to tmp/replay/, which Godot does not import.
set -euo pipefail
source "$(dirname "$0")/../tools/godot.sh"
cd "$ROOT"
OUT="$ROOT/tmp/replay"
rm -rf "$OUT" && mkdir -p "$OUT"
ENGINE=("$GODOT" --headless --fixed-fps 60 --path .)
CLI=res://addons/gateri_replay/cli/main.gd

# slug -> what its GEMLEAP_SUMMARY line must contain
declare -A EXPECT=(
  [idle_settle]="gems=0/21 deaths=0 jumps=0"
  [run_right_collect]="gems=4/21 deaths=0 jumps=0"
  [run_reverse]="gems=2/21 deaths=0 jumps=0"
  [jump_full]="gems=0/21 deaths=0 jumps=1"
  [jump_short_hop]="gems=0/21 deaths=0 jumps=1"
  [jump_run_collect]="gems=6/21 deaths=0 jumps=2"
  [slime_death]="gems=0/17 deaths=1 jumps=0 slimes_alive=6/6"
  [slime_stomp]="gems=2/17 deaths=0 jumps=1 slimes_alive=5/6"
)
SLUGS=($(printf '%s\n' "${!EXPECT[@]}" | sort))
fail() { echo "replay: $1" >&2; exit 1; }

# The vendored toolkit is the released one: its tree hash is the one docs/VENDORED.md records.
pinned="$(grep -o 'tree hash `[0-9a-f]\{64\}`' docs/VENDORED.md | grep -o '[0-9a-f]\{64\}' | head -n 1)"
actual="$(python3 tools/tree_hash.py addons/gateri_replay)"
[[ -n "$pinned" && "$pinned" == "$actual" ]] || fail "addons/gateri_replay is not the tree docs/VENDORED.md pins (pinned ${pinned:-none}, found $actual)"

# A fresh checkout imports twice: the first pass can parse a resource before the images it names are imported, and
# only the second says whether the project is clean.
"${ENGINE[@]}" --import > "$OUT/import-first.log" 2>&1 || true
"${ENGINE[@]}" --import > "$OUT/import.log" 2>&1 || true
if grep -qE 'SCRIPT ERROR|Parse Error' "$OUT/import.log"; then fail "script errors on import, see tmp/replay/import.log"; fi

# Every script compiles with the warnings this game keeps at zero as errors (project.godot [debug]); the editor's debugger shows the
# same warnings, which a headless run never prints.
"${ENGINE[@]}" --script res://tests/script_warnings.gd > "$OUT/script_warnings.log" 2>&1 \
  || fail "a script has a warning that is an error here, see tmp/replay/script_warnings.log: $(grep -m2 -E 'Parse Error|did not compile' "$OUT/script_warnings.log" | tr '\n' ' ')"
! grep -qE 'SCRIPT ERROR|Parse Error|Failed to load script' "$OUT/script_warnings.log" || fail "a script printed an error while loading, see tmp/replay/script_warnings.log"
grep -q '^SCRIPT_WARNINGS scripts=[1-9]' "$OUT/script_warnings.log" || fail "the script warning check loaded no script"
echo "WARNINGS  $(grep '^SCRIPT_WARNINGS' "$OUT/script_warnings.log")"

for slug in "${SLUGS[@]}"; do
  "${ENGINE[@]}" --script "$CLI" -- run --scenario="$slug" --output="$OUT/$slug" > "$OUT/$slug.log" 2>&1 \
    || fail "recording $slug failed, see tmp/replay/$slug.log"
  grep -q "SCENARIO_RUN completed" "$OUT/$slug.log" || fail "recording $slug did not complete"
  summary="$(grep -m1 '^GEMLEAP_SUMMARY' "$OUT/$slug.log")" || fail "recording $slug printed no summary"
  for want in ${EXPECT[$slug]}; do
    [[ " $summary " == *" $want "* ]] || fail "$slug: expected $want, got: $summary"
  done
  echo "RECORD  $slug  ${summary#GEMLEAP_SUMMARY }"
done

for slug in "${SLUGS[@]}"; do
  "${ENGINE[@]}" --script "$CLI" -- verify "$OUT/$slug/tape.json" > "$OUT/$slug.verify.log" 2>&1 \
    || fail "verify $slug failed: $(tail -n 3 "$OUT/$slug.verify.log" | tr '\n' ' ')"
  echo "VERIFY  $slug  exit 0"
done

REVERSED=($(printf '%s\n' "${SLUGS[@]}" | sort -r))
"${ENGINE[@]}" --script res://tests/replay_chain.gd -- "$OUT" "${SLUGS[@]}" "${REVERSED[@]}" > "$OUT/chain.log" 2>&1 \
  || fail "the chained replay failed: $(grep -E 'CHAIN|diverged' "$OUT/chain.log" | tail -n 4 | tr '\n' ' ')"
grep '^CHAIN ok' "$OUT/chain.log"

# Negative controls, each on a copy of the project under tmp/ so the working tree is never edited.
copy_project() {
  rm -rf "$1" && mkdir -p "$1"
  tar --exclude=./tmp --exclude=./.git -cf - . | tar -xf - -C "$1"
}
# 1. The rules changed: gravity edited in the game's own script. A tape is bound to the rules it was recorded under, so
#    the replay is refused by the domain's name before a tick is judged.
copy_project "$OUT/rules"
sed -i 's/@export var gravity: float = 980.0/@export var gravity: float = 980.98/' "$OUT/rules/game/player/player_tuning.gd"
grep -q 'gravity: float = 980.98' "$OUT/rules/game/player/player_tuning.gd" || fail "the rules control did not change the gravity"
if (cd "$OUT/rules" && "${ENGINE[@]}" --script "$CLI" -- verify "$OUT/jump_full/tape.json" > "$OUT/rules.log" 2>&1); then
  fail "verify passed a tape on a game whose rules changed"
fi
grep -q 'gemleap_rules' "$OUT/rules.log" || fail "the rules control was refused, but not by the rules domain: $(tail -n 3 "$OUT/rules.log" | tr '\n' ' ')"
echo "CONTROL rules edited: $(grep -m1 'gemleap_rules' "$OUT/rules.log" | cut -c1-160)"
# 2. Something the rules hash cannot see changed gravity by one part in a thousand (here the host, which no rules domain
#    covers, standing in for the engine, a native library or code outside the hashed folders). The tape is accepted, the
#    replay runs, and `verify` names the first tick and field that moved.
# The control tape is recorded with a checkpoint every tick (the recordings above keep the default of one every half
# second), so the first tick that moved is the first tick named.
GATERI_REPLAY_CHECKPOINT_INTERVAL=1 "${ENGINE[@]}" --script "$CLI" -- run --scenario=jump_full --output="$OUT/jump_full_dense" \
  > "$OUT/jump_full_dense.log" 2>&1 || fail "the dense recording failed"
copy_project "$OUT/drift"
sed -i 's/^\t_viewport.add_child(_level)$/\t_viewport.add_child(_level)\n\t_level.player.tuning = _level.player.tuning.duplicate()\n\t_level.player.tuning.gravity *= 1.001/' "$OUT/drift/replay/GemleapHost.gd"
grep -q 'gravity \*= 1.001' "$OUT/drift/replay/GemleapHost.gd" || fail "the drift control did not change the gravity"
if (cd "$OUT/drift" && "${ENGINE[@]}" --script "$CLI" -- verify "$OUT/jump_full_dense/tape.json" > "$OUT/drift.log" 2>&1); then
  fail "verify passed a tape on a game with gravity 0.1 percent heavier"
fi
grep -q 'diverged at tick' "$OUT/drift.log" || fail "the drift control named no divergent tick: $(tail -n 3 "$OUT/drift.log" | tr '\n' ' ')"
echo "CONTROL gravity x1.001: $(grep -m1 'diverged at tick' "$OUT/drift.log")"
# 3. A new warning must fail the check: an integer division planted in a copy of the level script.
copy_project "$OUT/warning"
printf '\nstatic func planted_division(a: int) -> int:\n\treturn a / 2\n' >> "$OUT/warning/game/level/level.gd"
(cd "$OUT/warning" && "${ENGINE[@]}" --script res://tests/script_warnings.gd > "$OUT/warning.log" 2>&1) || true
grep -qE 'SCRIPT ERROR|Failed to load script' "$OUT/warning.log" || fail "the script warning check passed a planted integer division"
grep -q 'Integer division' "$OUT/warning.log" || fail "the planted warning was refused, but not as an integer division: $(tail -n 3 "$OUT/warning.log" | tr '\n' ' ')"
echo "CONTROL planted integer division: refused"
echo "replay: ${#SLUGS[@]} scenarios recorded, verified in a fresh process, chained equal to fresh, both negative controls refused"
