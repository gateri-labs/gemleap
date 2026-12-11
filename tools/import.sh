#!/usr/bin/env bash
# Makes sure the import cache (.godot/imported) is complete before the game starts. A fresh checkout has none; two
# headless import passes create it (the first can parse a resource before its images are imported, so its errors are
# expected and shown only if the second pass also fails). A cache folder alone does not count: a launch that was
# interrupted, or a plain `godot --path .` run, leaves a partial one, and then art, fonts and the UI theme fail to load.
# The marker file is written only after a pass without script errors, so a partial cache is rebuilt.
# Needs GODOT and ROOT from tools/godot.sh.
# The marker holds the engine version, so a cache built by another version is rebuilt. The global class cache must exist too:
# without it every class_name ("Match", "UnitState" ...) fails to resolve.
MARKER="$ROOT/.godot/gemleap-import-ok"
ENGINE="$("$GODOT" --version 2> /dev/null | head -n 1)"
if [[ -f "$MARKER" && "$(cat "$MARKER")" == "$ENGINE" && -d "$ROOT/.godot/imported" && -f "$ROOT/.godot/global_script_class_cache.cfg" ]]; then
  return 0 2> /dev/null || exit 0
fi
echo "Importing the project (about a minute)..." >&2
mkdir -p "$ROOT/tmp"
"$GODOT" --headless --fixed-fps 60 --path "$ROOT" --import > "$ROOT/tmp/import-1.log" 2>&1 || true
if ! "$GODOT" --headless --fixed-fps 60 --path "$ROOT" --import > "$ROOT/tmp/import-2.log" 2>&1; then
  echo "Import failed; the log follows (also in tmp/import-2.log):" >&2
  cat "$ROOT/tmp/import-2.log" >&2
  exit 1
fi
if grep -qE 'SCRIPT ERROR|Parse Error' "$ROOT/tmp/import-2.log"; then
  grep -E 'SCRIPT ERROR|Parse Error' "$ROOT/tmp/import-2.log" >&2
  echo "Import finished with script errors (tmp/import-2.log); it will run again next time." >&2
  exit 1
elif [[ ! -f "$ROOT/.godot/global_script_class_cache.cfg" ]]; then
  echo "Import ran but .godot/global_script_class_cache.cfg is missing, so class names cannot resolve (tmp/import-2.log)." >&2
  exit 1
else
  # Another engine line printed as an error (an audio device, a driver, a font fallback) is not this project's: show it, go on.
  if grep -q 'ERROR' "$ROOT/tmp/import-2.log"; then
    echo "Note: the import printed engine errors that are not script errors (tmp/import-2.log); the game starts anyway:" >&2
    grep 'ERROR' "$ROOT/tmp/import-2.log" | head -n 5 >&2
  fi
  printf '%s\n' "$ENGINE" > "$MARKER"
fi
