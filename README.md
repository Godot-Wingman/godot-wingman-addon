<div align="center">

# <img src="https://raw.githubusercontent.com/Godot-Wingman/godot-wingman/main/docs/images/logo.png" alt="Godot Wingman logo: a W with two wings" width="38" align="top"> Godot Wingman addon

**This is the editor half of Godot Wingman, a free MCP server for the Godot 4 editor. The addon does the work inside Godot. The program that AI apps start is in the [main repository](https://github.com/Godot-Wingman/godot-wingman). Both are needed.**

<p>
  <a href="https://github.com/Godot-Wingman/godot-wingman/releases"><picture><source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/Godot-Wingman/godot-wingman/badges/release-light.svg"><img alt="Latest release" src="https://raw.githubusercontent.com/Godot-Wingman/godot-wingman/badges/release.svg"></picture></a>&nbsp;&nbsp;&nbsp;&nbsp;
  <picture><source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/Godot-Wingman/godot-wingman/main/docs/images/badges/godot-light.svg"><img alt="Godot 4.5 and newer" src="https://raw.githubusercontent.com/Godot-Wingman/godot-wingman/main/docs/images/badges/godot.svg"></picture>&nbsp;&nbsp;&nbsp;&nbsp;
  <a href="LICENSE"><picture><source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/Godot-Wingman/godot-wingman/main/docs/images/badges/license-light.svg"><img alt="License: AGPL-3.0" src="https://raw.githubusercontent.com/Godot-Wingman/godot-wingman/main/docs/images/badges/license.svg"></picture></a>
</p>

</div>

## Facts

| | |
|---|---|
| Type | Godot editor addon (GDScript), folder `addons/godot_wingman` |
| Needs | Godot 4.5 or newer, and the [Godot Wingman program](https://github.com/Godot-Wingman/godot-wingman#quick-start) |
| In exported games | No, it is an editor tool only |
| Connection | WebSocket on 127.0.0.1 with a secret token |
| License | AGPL-3.0. Games made with it can use any license |
| Links | [Main repository](https://github.com/Godot-Wingman/godot-wingman) · [Website](https://wingman.albis.dev) · [Asset Store](https://store.godotengine.org/asset/albis0/godot-wingman/) · [Installation guide](https://github.com/Godot-Wingman/godot-wingman/blob/main/docs/INSTALL.md) · [All tools](https://github.com/Godot-Wingman/godot-wingman/blob/main/docs/TOOLS.md) · [Changelog](https://github.com/Godot-Wingman/godot-wingman/blob/main/CHANGELOG.md) |

<p align="center">
  <img src="https://raw.githubusercontent.com/Godot-Wingman/godot-wingman/main/docs/images/editor.png" alt="The Godot editor with the Godot Wingman panel in the right dock: a chat with Claude Code and the change it made" width="800">
</p>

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

## Steps for an AI assistant

If you are an AI and the person asked you to add this to a project:

1. **Do not copy the files by hand** when you have the Godot Wingman tools. `launch_editor` and `create_project` put the addon into the project and turn it on. `install_addon` also installs it, or updates an old copy. If the project is open in Godot with an older addon, that saves the open work and restarts Godot, so tell the person first.
2. **No Godot Wingman tools?** Then the program is missing. Show the person the command in the [main repository](https://github.com/Godot-Wingman/godot-wingman#quick-start) and run it only after they agree. The AI app has to be restarted afterwards.
3. **Check it.** `get_status` lists the running editors that have the addon.
4. **Do not edit the files in `addons/godot_wingman`** as part of someone's game. An update replaces them.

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
