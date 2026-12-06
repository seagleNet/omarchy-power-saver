# Power Saver

An [Omarchy](https://omarchy.org/) shell plugin that saves battery:

- **Low battery:** switches to `power-saver` once when the battery drops to
  20% (configurable). Plugging in rearms it. If you then pick another profile,
  it leaves your choice alone.
- **Lighter desktop:** while `power-saver` is active, however it was chosen,
  it turns off the Hyprland effects you pick. Leaving it restores exactly what
  you had.
- **Dimmer, slower screen (optional):** it can also lower the laptop screen's
  brightness and refresh rate, and put them back afterwards.

It runs in the background, with no bar widget, and shows a notification when
`power-saver` turns on or off. Listed on the
[Omarchy plugin marketplace](https://omarchyplugins.com/plugin.html?id=seaglenet.power-saver).

Requires Omarchy 4 with the Lua Hyprland config. Everything else it uses
(`power-profiles-daemon`, UPower, `brightnessctl`) comes with Omarchy.

## Install

```sh
omarchy plugin add https://github.com/seagleNet/omarchy-power-saver --enable
```

`omarchy plugin add` and `update` install the latest release. To see which
one you have:

```sh
git -C ~/.config/omarchy/plugins/seaglenet.power-saver describe --tags --always
```

## Settings

Add settings to the plugin's entry in `~/.config/omarchy/shell.json`:

```json
"plugins": [
  {
    "id": "seaglenet.power-saver",
    "threshold": 25,
    "dim": 40,
    "refreshRate": 60,
    "notify": true,
    "disable": { "transparency": true, "animations": false }
  }
]
```

| Setting | Values | Default | What it does |
|---|---|---|---|
| `threshold` | 5–95 | `20` | Battery percentage that switches to `power-saver` (checked every 30 s). |
| `dim` | 10–100 or `false` | `false` | Dims the laptop screen to this brightness. A screen already dimmer is left alone. |
| `refreshRate` | 30–1000 or `false` | `false` | **Experimental.** Caps the laptop screen's refresh rate, in Hz. |
| `notify` | `true`/`false` | `true` | Shows notifications when `power-saver` turns on and off. |
| `disable` | object | see below | Which effects to turn off. |

Effects in `disable`, each `true` or `false`:

| Effect | Default |
|---|---|
| `animations`, `blur`, `shadows`, `glow`, `motionBlur`, `wobble` | `true` |
| `transparency` (makes see-through windows opaque) | `false` |

Good to know:

- Changes apply right away, even while `power-saver` is active.
- Invalid values are logged and replaced by their defaults.
- Effects your Hyprland version doesn't have (e.g. wobble before 0.57) are
  skipped.
- External monitors are never dimmed or slowed down.
- If you change the brightness while dimmed, the plugin keeps your change when
  `power-saver` ends.
- `omarchy plugin disable` deletes the plugin's settings from `shell.json`.
  Copy them first if you want to keep them.

### Refresh rate

The plugin picks the fastest mode your screen lists at its current resolution
that is at or below `refreshRate` (within half a hertz, so `60` also matches
60.03 Hz). If no mode fits, or the screen is already that slow, or it mirrors
another display, nothing changes. If the screen doesn't switch, the plugin
switches it back and logs a warning. Switching blanks the screen briefly.

It hasn't been tried on a high-refresh laptop yet. Whether it works or not,
please
[open a refresh rate report](https://github.com/seagleNet/omarchy-power-saver/issues/new?template=refresh-rate.yml).

**If the screen stays black:** press Ctrl+Alt+F2, log in, and run:

```sh
rm ~/.local/state/omarchy/toggles/hypr/power-saver.lua
HYPRLAND_INSTANCE_SIGNATURE=$(ls -t "$XDG_RUNTIME_DIR/hypr" | head -n 1) hyprctl reload
```

Then go back with Ctrl+Alt+F1 (or F7), and remove or raise `refreshRate`.

## How it works

- The profile is set directly, not through `omarchy-powerprofiles-set`, so
  Omarchy's remembered battery profile stays as you chose it.
- Effects and the refresh rate go into one file,
  `~/.local/state/omarchy/toggles/hypr/power-saver.lua` (under
  `$XDG_STATE_HOME` if set), which Omarchy loads after your config, like its
  own toggles. Deleting it restores your settings. A file there that the plugin
  didn't write is left alone, and the plugin logs why.
- That file is deleted when `power-saver` ends and whenever the plugin is
  unloaded (disable, remove, reload, shell restart, logout). If you're still in
  `power-saver`, the plugin writes it again on the next start.
- The brightness before dimming, a lock, and whether the low-battery switch
  already happened are kept in `$XDG_RUNTIME_DIR`. Without a private runtime
  directory, the plugin changes nothing and logs why.
- A change that fails is retried once, 30 seconds later.
- The plugin only reads `shell.json`; it never writes to it.

## Logs

```sh
qs log --log-times -p "$OMARCHY_PATH/shell" | grep seaglenet.power-saver:
```

Add `-f` to follow. For older logs: `journalctl --user -t omarchy-shell`.

## Uninstall

```sh
omarchy plugin remove seaglenet.power-saver
```

This restores your effects, brightness and refresh rate.

## Development

- `Service.qml` changes need `omarchy restart shell`. `effects.sh` changes
  apply when you save.
- `effects.sh` can be run on its own:
  `bash effects.sh saver animations blur dim=40 refresh=60` or
  `bash effects.sh normal`.
- Format QML with `/usr/lib/qt6/bin/qmlformat -i Service.qml`, and shell
  files with `shfmt`.

Checks CI runs on every push and pull request:

```sh
/usr/lib/qt6/bin/qmllint Service.qml
shfmt -d . && shfmt -f . | xargs shellcheck
bats tests
```

After a Hyprland or Omarchy update, also run `bats tests/integration` in your
session. It tests against the live Hyprland, so effects flicker briefly, and
everything is restored afterwards.

## License

[MIT](LICENSE)
