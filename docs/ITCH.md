# itch.io page copy: Gemleap (free sample)

Draft for the itch page. Price: free. Code under MIT, art and audio under CC0 (`LICENSE`, `LICENSE-ASSETS`).

**Title:** Gemleap

**Short description (under 100 characters):** A short pixel-art platformer, and the sample game for the Gateri tools for Godot 4.

**Tags:** platformer, pixel-art, godot, open-source, sample, tools

## Page text

Gemleap is a short platformer with three levels. Run, jump, collect gems, stomp slimes, dodge spikes and reach the portal. It's a finished game, and it's also the sample project for our Godot tools.

**The game**

- Three levels: Meadow Path, Slime Hills and Spike Ridge.
- Coyote time, a jump buffer and variable jump height, all tuned in one resource you can edit.
- Squash and stretch, landing dust, sparkles and a camera shake when you stomp.
- Your best time, gems, deaths and jumps for each level are saved between runs.
- We made all the art, the font, the sound effects and the music ourselves. No outside assets.

**The sample**

Gemleap is deterministic. The same button presses play out the same way, tick for tick. The project comes with the free Gateri Replay toolkit already set up:

```
tests/replay.sh
```

It records eight short runs and verifies each one in a fresh process. Then it changes the gravity on a copy of the game, and shows the tool catching the change and naming the first tick and field that moved. It takes under a minute.

The project is built from standard Godot nodes: `CharacterBody2D`, a `TileMapLayer` with terrains, `Parallax2D`, `AnimatedSprite2D`, `Area2D`, a `Theme`, and a scene per level. Borrow whatever is useful.

**Requirements.** Godot 4.7.2 to open the project. Tested on Linux. We haven't tested on Windows yet.

## Support

Open an issue on GitHub: https://github.com/gateri-labs/gemleap/issues
