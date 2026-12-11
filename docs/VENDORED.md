# Vendored code

| Folder | From | Commit | Licence |
|---|---|---|---|
| `addons/gateri_stats/` | `gateri-godot-stats` 0.1.0 | `c957c823066d15a45a6fa9af5a5d434c78e29bb1` | MIT (`addons/gateri_stats/LICENSE`) |
| `addons/gateri_replay/` | `gateri-godot-replay` (Basic edition) 1.2.0, `addons/gateri_replay/` tree hash `fc738d498ecc9b1cecfb01cb12cab71298fc990badaec8cfbfb630435a8cf4e3` (whole-export hash `9739ea196a05a0f3b203596cff22f7619bf6af6ede4f92fe5c774227478b561c`) | `276a45ebd5ea7b2487dff2ce0def7f10f9feaf9c`, tag `v1.1.0`, the same addon tree as candidate `8dc7fc50` | MIT (`LICENSE` in the Basic repository) |

Each folder is a straight copy of the source's folder at that commit. Don't edit it. To update it, copy a newer
commit over it and change its row. The plugins are not enabled in Project Settings, which the addons say is optional.

`addons/gateri_replay/` is the export's `addons/gateri_replay/` folder, copied whole. The export's second folder, the
GdUnit4 bridge `addons/gateri_replay_gdunit/`, is left out because it needs GdUnit4. The tree hash covers the whole
export (both folders), so a later export of the same commit prints the same value. The settings the plugin would
register are written in `project.godot` instead.
