# Godot Wingman addon

The Godot editor addon of [Godot Wingman](https://github.com/Godot-Wingman/godot-wingman). It runs inside
the editor, and the Godot Wingman program (the MCP server, in the main repository) talks to it on your
own computer.

## Install

The easiest way is to install Godot Wingman from the main repository: it puts this addon into your
project for you.

By hand: copy `addons/godot_wingman` into your project's `addons` folder, then turn on Godot Wingman in
Project Settings > Plugins.

## Development

This repository holds only the addon. Tests that drive a real editor live in the main repository, which
includes this one as the `addon` submodule. Make changes there and commit them in the submodule.

The addon and the program share one version number (`plugin.cfg` here, `package.json` there).

## License

GNU Affero General Public License v3.0. See [LICENSE](LICENSE). The addon is an editor tool and is left
out of exported games.
