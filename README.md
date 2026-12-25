<p align="center">
  <img src="https://raw.githubusercontent.com/Godot-Wingman/godot-wingman/main/docs/images/logo.png" alt="Godot Wingman logo: a W with two wings" width="112">
</p>

<h1 align="center">Godot Wingman addon</h1>

<p align="center">
  <b>The half of Godot Wingman that lives inside the Godot editor.</b><br>
  Your AI app builds scenes, writes scripts, plays the game and reads the errors, in your open editor.
</p>

<p align="center">
  <img alt="Made for Godot 4.5 and newer" src="https://raw.githubusercontent.com/Godot-Wingman/godot-wingman/main/docs/images/badges/godot.svg">
  <img alt="GDScript and C#" src="https://raw.githubusercontent.com/Godot-Wingman/godot-wingman/main/docs/images/badges/gdscript-csharp.svg">
  <a href="LICENSE"><img alt="License: AGPL-3.0" src="https://raw.githubusercontent.com/Godot-Wingman/godot-wingman/main/docs/images/badges/license.svg"></a>
</p>

<p align="center">
  <a href="https://wingman.albis.dev"><b>Website</b></a> ·
  <a href="https://store.godotengine.org/asset/albis0/godot-wingman/"><b>Asset Store</b></a> ·
  <a href="https://github.com/Godot-Wingman/godot-wingman"><b>Main repository</b></a> ·
  <a href="https://github.com/Godot-Wingman/godot-wingman/blob/main/docs/INSTALL.md"><b>Installation guide</b></a> ·
  <a href="https://github.com/Godot-Wingman/godot-wingman/blob/main/CHANGELOG.md"><b>Changelog</b></a>
</p>

<p align="center">
  <img src="https://raw.githubusercontent.com/Godot-Wingman/godot-wingman/main/docs/images/gameplay.gif" alt="A game played through Godot Wingman: the player crosses a town square, talks to a merchant and fells trees in a forest" width="640">
</p>

<p align="center"><sub>The author's own game, played with key presses and clicks sent through Godot Wingman.</sub></p>

## How the two halves fit

```
AI app  ──▶  Godot Wingman program (MCP server, main repository)
                    │  local connection on 127.0.0.1, secret token
                    ▼
             Godot editor + this addon
```

The program is what your AI app starts. This addon does the work in the editor:

- **Changes with undo.** Scene and inspector changes go through Godot's undo history, so Ctrl+Z works.
- **A panel in the editor.** See which AI apps are connected, choose what each one may do, follow and take back changes, and chat with them.
- **Checkpoints, like the saves of a game.** Saved by themselves while something changes and before every run of the game. Go back to any of them, also after closing Godot.
- **Wingman AI.** An AI built into the panel, for people without an AI app of their own. It starts with a free model that needs no account.
- **Only in the editor.** The addon is never part of an exported game.

## Install

**Recommended:** install Godot Wingman from the
[main repository](https://github.com/Godot-Wingman/godot-wingman#quick-start). The program puts this addon
into your project for you. When the addon is older than the program, your AI updates it, restarts Godot and
connects again.

**From Godot:**

1. Install it from the [Asset Store](https://store.godotengine.org/asset/albis0/godot-wingman/), or copy the `addons/godot_wingman` folder into your
   project's `addons` folder. Replacing an older copy? Delete the old folder first.
2. Turn on **Godot Wingman** in Project > Project Settings > Plugins.
3. Open the Godot Wingman panel (a tab next to the Inspector) and click **Connect AI apps**. If the program is
   missing, the window installs it or shows the command for it.

Requires Godot 4.5 or newer.

## Development

This repository holds only the addon. The main repository includes it as the `addon` submodule, and the
tests that drive a real editor live there:

```sh
git clone --recurse-submodules https://github.com/Godot-Wingman/godot-wingman.git
```

The addon and the program share one version number (`plugin.cfg` here, `package.json` there). Read
[CONTRIBUTING.md](https://github.com/Godot-Wingman/godot-wingman/blob/main/CONTRIBUTING.md) before opening a
pull request.

## License

[GNU AGPL-3.0](LICENSE). The addon is an editor tool and is left out of exported games, so games you make
with it are yours, under any license.

Godot Wingman is a community project. It is not made by, affiliated with or endorsed by the Godot
Foundation. "Godot" is a trademark of the Godot Foundation.
