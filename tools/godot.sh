#!/usr/bin/env bash
# Sourced by the other scripts. Sets GODOT to the engine binary: $GODOT if set, else the path written in the
# git-ignored file godot.local at the repository root, else the first Godot 4.7 found. Tested with Godot 4.7.2.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -z "${GODOT:-}" && -f "$ROOT/godot.local" ]]; then
  GODOT="$(head -n 1 "$ROOT/godot.local")"
fi
# Gemleap is built and tested on Godot 4.7.x. An older engine fails in confusing ways (no class names, no imported art), so a
# binary that is not 4.7 is skipped when searching and refused when it was named explicitly.
GODOT_WANT="4.7"
godot_is_wanted() { local v; v="$("$1" --version 2> /dev/null | head -n 1)" || return 1; [[ "$v" == "$GODOT_WANT".* ]]; }
if [[ -z "${GODOT:-}" ]]; then
  # Look for the engine in the usual places: PATH (godot, godot4), a sibling checkout's pinned
  # .tools/bin/godot (the Gateri workspace layout), then Godot_v4.7*-stable_linux* under ~/Godot or ~/.local/bin.
  # The first one that reports 4.7 wins; the others are remembered only to say what was found.
  GODOT_SEEN=""
  for cand in godot godot4 "$ROOT"/../*/.tools/bin/godot "$HOME"/Godot/Godot_v4.7*stable_linux* "$HOME"/.local/bin/godot; do
    if command -v "$cand" > /dev/null 2>&1; then
      if godot_is_wanted "$cand"; then GODOT="$cand"; break; fi
      GODOT_SEEN+="  $cand: $("$cand" --version 2> /dev/null | head -n 1)"$'\n'
    fi
  done
fi
GODOT="${GODOT:-godot}"
# Scratch output (logs, captures) goes in tmp/, which Godot must not import as game content.
mkdir -p "$ROOT/tmp"
touch "$ROOT/tmp/.gdignore"
if ! command -v "$GODOT" > /dev/null 2>&1 || ! godot_is_wanted "$GODOT"; then
  {
    if command -v "$GODOT" > /dev/null 2>&1; then
      echo "Gemleap needs Godot $GODOT_WANT.x (tested with 4.7.2), but $GODOT is: $("$GODOT" --version 2> /dev/null | head -n 1)"
    else
      echo "Godot $GODOT_WANT.x (tested with 4.7.2) not found."
    fi
    [[ -n "${GODOT_SEEN:-}" ]] && printf 'Other engines found, all the wrong version:\n%s' "$GODOT_SEEN"
    cat <<MSG
Point Gemleap at 4.7.2 with one of:
  GODOT=/path/to/godot ./run.sh
  echo /path/to/godot > godot.local     (git ignores it)
  or put it on PATH as "godot"
Get 4.7.2 (stable) from https://godotengine.org/download/archive/4.7.2-stable/
MSG
  } >&2
  exit 2
fi
