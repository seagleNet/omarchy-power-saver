#!/usr/bin/env bats
# Tests for effects.sh, run against the fake hyprctl in tests/bin with a
# throwaway HOME and XDG_RUNTIME_DIR.

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    export PATH="$BATS_TEST_DIRNAME/bin:$PATH"
    export HOME="$BATS_TEST_TMPDIR/home"
    export XDG_RUNTIME_DIR="$BATS_TEST_TMPDIR/run"
    # effects.sh writes toggles under it; the throwaway HOME's default instead.
    unset XDG_STATE_HOME
    export HYPRCTL_LOG="$BATS_TEST_TMPDIR/hyprctl.log"
    export BRIGHTNESS_FILE="$BATS_TEST_TMPDIR/brightness"
    mkdir -p "$HOME" "$XDG_RUNTIME_DIR"
    : >"$HYPRCTL_LOG"
    echo 800 >"$BRIGHTNESS_FILE"
    STATE="$XDG_RUNTIME_DIR/seaglenet-power-saver.brightness"
    TOGGLE="$HOME/.local/state/omarchy/toggles/hypr/power-saver.lua"
    HEADER="-- Written by the seaglenet.power-saver shell plugin while power-saver is active."
}

# Runs the script the way Service.qml does: its text through `bash -c`.
effects() {
    run bash -c "$(<"$REPO/effects.sh")" power-saver "$@"
}

reloads() {
    grep -c '^reload config-only$' "$HYPRCTL_LOG" || true
}

@test "saver writes every effect to the toggle file and reloads once" {
    effects saver animations blur shadows glow motionBlur wobble transparency
    [ "$status" -eq 0 ]
    [ "$output" = $'off animations\noff blur\noff shadows\noff glow\noff motionBlur\noff wobble\noff transparency' ]
    expected="$HEADER
hl.config({ animations = { enabled = false } })
hl.config({ decoration = { blur = { enabled = false } } })
hl.config({ decoration = { shadow = { enabled = false } } })
hl.config({ decoration = { glow = { enabled = false } } })
hl.config({ decoration = { motion_blur = { enabled = false } } })
hl.config({ decoration = { wobble = { enabled = false } } })
o.window({ tag = \"transparent-window\" }, { opacity = \"1 1\" })"
    [ "$(cat "$TOGGLE")" = "$expected" ]
    [ -z "$(tail -c1 "$TOGGLE")" ] # ends in a newline
    [ "$(reloads)" -eq 1 ]
}

@test "saver skips effects the running Hyprland has no option for" {
    HYPRCTL_UNSUPPORTED="decoration.wobble.enabled decoration.glow.enabled" \
        effects saver animations glow wobble
    [ "$status" -eq 0 ]
    [ "$output" = $'off animations\nskipped glow\nskipped wobble' ]
    [ "$(cat "$TOGGLE")" = "$HEADER
hl.config({ animations = { enabled = false } })" ]
}

@test "an unchanged saver run leaves the file alone and does not reload" {
    effects saver animations blur
    [ "$(reloads)" -eq 1 ]
    effects saver animations blur
    [ "$status" -eq 0 ]
    [ "$output" = $'off animations\noff blur' ]
    [ "$(reloads)" -eq 1 ]
}

@test "normal removes the toggle file and reloads" {
    effects saver animations
    effects normal
    [ "$status" -eq 0 ]
    [ "$output" = "restored" ]
    [ ! -e "$TOGGLE" ]
    [ "$(reloads)" -eq 2 ]
}

@test "an unknown effect fails without touching the file" {
    effects saver animations
    before="$(cat "$TOGGLE")"
    effects saver blur sparkles
    [ "$status" -eq 1 ]
    [ "$output" = $'off blur\nerror: unknown effect sparkles' ]
    [ "$(cat "$TOGGLE")" = "$before" ]
    [ "$(reloads)" -eq 1 ]
}

@test "a failed reload is reported" {
    HYPRCTL_FAIL_RELOAD=1 effects saver animations
    [ "$status" -eq 1 ]
    [ "$output" = $'off animations\nerror: hyprctl failed: reload refused' ]
}

brightness() {
    cat "$BRIGHTNESS_FILE"
}

@test "dim lowers the backlight and normal puts it back" {
    effects saver dim=30 animations
    [ "$status" -eq 0 ]
    [ "$output" = $'off animations\ndimmed 80 30' ]
    [ "$(brightness)" -eq 300 ]
    [ "$(cat "$STATE")" = "panel 800 300" ]
    effects normal
    [ "$status" -eq 0 ]
    [ "$output" = $'restored\nbrightness restored 80' ]
    [ "$(brightness)" -eq 800 ]
    [ ! -e "$STATE" ]
}

@test "dim alone writes no toggle file and does not reload" {
    effects saver dim=30
    [ "$status" -eq 0 ]
    [ "$output" = "dimmed 80 30" ]
    [ ! -e "$TOGGLE" ]
    [ "$(reloads)" -eq 0 ]
}

@test "dim never raises the backlight" {
    echo 200 >"$BRIGHTNESS_FILE"
    effects saver dim=30
    [ "$status" -eq 0 ]
    [ "$output" = "not dimmed 20" ]
    [ "$(brightness)" -eq 200 ]
    effects normal
    [ "$output" = "" ]
    [ "$(brightness)" -eq 200 ]
}

@test "a brightness changed while dimmed is kept" {
    effects saver dim=30
    echo 500 >"$BRIGHTNESS_FILE"
    effects saver dim=20
    [ "$status" -eq 0 ]
    [ "$output" = "brightness kept 50" ]
    [ "$(brightness)" -eq 500 ]
    effects normal
    [ "$output" = "brightness kept 50" ]
    [ "$(brightness)" -eq 500 ]
    [ ! -e "$STATE" ]
}

@test "a new dim level applies from the brightness before dimming" {
    effects saver dim=30
    effects saver dim=50
    [ "$output" = "dimmed 80 50" ]
    [ "$(brightness)" -eq 500 ]
    effects saver dim=90
    [ "$output" = "not dimmed 80" ]
    [ "$(brightness)" -eq 800 ]
}

@test "saver without dim puts the brightness back" {
    effects saver dim=30 blur
    effects saver blur
    [ "$status" -eq 0 ]
    [ "$output" = $'off blur\nbrightness restored 80' ]
    [ "$(brightness)" -eq 800 ]
}

@test "a driver rounding the level does not count as a change" {
    BRIGHTNESS_STEP=64 effects saver dim=30
    [ "$output" = "dimmed 80 26" ]
    [ "$(brightness)" -eq 256 ]
    effects normal
    [ "$output" = "brightness restored 80" ]
    [ "$(brightness)" -eq 800 ]
}

@test "dim without a backlight is reported and changes nothing" {
    BRIGHTNESS_NONE=1 effects saver dim=30 animations
    [ "$status" -eq 0 ]
    [ "$output" = $'off animations\nno backlight' ]
    [ ! -e "$STATE" ]
}

@test "an invalid dim level fails without touching anything" {
    # Leading zeros too: bash arithmetic would read them as octal.
    for level in 0 1 9 101 abc "" 08 030; do
        effects saver animations "dim=$level"
        [ "$status" -eq 1 ]
        [[ $output == *"error: invalid dim level"* ]]
    done
    [ ! -e "$TOGGLE" ]
    [ "$(brightness)" -eq 800 ]
}

@test "a failed brightness change is reported" {
    BRIGHTNESS_FAIL_SET=1 effects saver dim=30
    [ "$status" -eq 1 ]
    [ "$output" = "error: brightnessctl failed: permission denied" ]
    [ ! -e "$STATE" ]
}

# The Lua effects.sh writes for a refresh rule, after the header.
refresh_rule() {
    echo "local power_saver_monitor = { output = \"eDP-1\", mode = \"2560x1600@$1\" } -- refresh rate was $2
hl.monitor(power_saver_monitor)
-- Again once the config is loaded, since the monitor panel's saved modes apply after this file.
hl.on(\"config.reloaded\", function() hl.monitor(power_saver_monitor) end)"
}

@test "refresh picks the fastest listed rate at or below the limit" {
    effects saver blur refresh=100
    [ "$status" -eq 0 ]
    [ "$output" = $'off blur\nrefresh 165 60' ]
    [ "$(cat "$TOGGLE")" = "$HEADER
hl.config({ decoration = { blur = { enabled = false } } })
$(refresh_rule 60 165)" ]
    [ "$(reloads)" -eq 1 ]
}

@test "refresh takes a listed rate within half a hertz above the limit" {
    HYPRCTL_MONITORS='[{"name": "eDP-1", "width": 2560, "height": 1600, "refreshRate": 144,
        "availableModes": ["2560x1600@144.00Hz", "2560x1600@60.03Hz"]}]' effects saver refresh=60
    [ "$output" = "refresh 144 60.03" ]
    grep -q '"2560x1600@60.03"' "$TOGGLE"
}

@test "refresh ignores rates offered only at another resolution" {
    effects saver refresh=40
    [ "$status" -eq 0 ]
    [ "$output" = "refresh unsupported 40" ]
    [ ! -e "$TOGGLE" ]
    [ "$(reloads)" -eq 0 ]
}

@test "refresh never raises the rate" {
    HYPRCTL_MONITORS='[{"name": "eDP-1", "width": 2560, "height": 1600, "refreshRate": 60.001,
        "availableModes": ["2560x1600@165.00Hz", "2560x1600@60.00Hz"]}]' effects saver refresh=120
    [ "$status" -eq 0 ]
    [ "$output" = "refresh kept 60" ]
    [ ! -e "$TOGGLE" ]
}

@test "refresh only touches the laptop screen" {
    HYPRCTL_MONITORS='[{"name": "DP-1", "width": 2560, "height": 1440, "refreshRate": 144,
        "availableModes": ["2560x1440@144.00Hz", "2560x1440@60.00Hz"]}]' effects saver refresh=60
    [ "$status" -eq 0 ]
    [ "$output" = "no laptop screen" ]
    [ ! -e "$TOGGLE" ]
}

@test "while lowered, the rate from before the rule is kept" {
    effects saver refresh=60
    export HYPRCTL_MONITORS='[{"name": "eDP-1", "width": 2560, "height": 1600, "refreshRate": 60,
        "availableModes": ["2560x1600@165.00Hz", "2560x1600@120.00Hz", "2560x1600@60.00Hz"]}]'
    effects saver refresh=60
    [ "$status" -eq 0 ]
    [ "$output" = "refresh 165 60" ]
    [ "$(reloads)" -eq 1 ]
    # A higher limit raises to it, from the rate before.
    effects saver refresh=120
    [ "$output" = "refresh 165 120" ]
    [ "$(cat "$TOGGLE")" = "$HEADER
$(refresh_rule 120 165)" ]
}

@test "normal and saver without refresh put the rate back" {
    effects saver blur refresh=60
    effects saver blur
    [ "$status" -eq 0 ]
    [ "$output" = $'off blur\nrefresh restored 165' ]
    [ "$(cat "$TOGGLE")" = "$HEADER
hl.config({ decoration = { blur = { enabled = false } } })" ]
    effects saver refresh=60
    effects normal
    [ "$output" = $'refresh restored 165\nrestored' ]
    [ ! -e "$TOGGLE" ]
}

@test "an invalid refresh rate fails without touching anything" {
    for rate in 0 29 1001 60.5 abc "" 060 0060; do
        effects saver "refresh=$rate"
        [ "$status" -eq 1 ]
        [[ $output == *"error: invalid refresh rate"* ]]
    done
    [ ! -e "$TOGGLE" ]
}

@test "an unsafe monitor name is refused" {
    HYPRCTL_MONITORS='[{"name": "eDP-1 \"})os.execute(\"x", "width": 2560, "height": 1600, "refreshRate": 165,
        "availableModes": ["2560x1600@60.00Hz"]}]' effects saver refresh=60
    [ "$status" -eq 1 ]
    [[ $output == "error: refusing the unsafe monitor name"* ]]
    [ ! -e "$TOGGLE" ]
}

@test "a mode the panel does not take is rolled back, keeping the effects" {
    HYPRCTL_REFUSE_MODE=1 effects saver blur refresh=60
    [ "$status" -eq 0 ]
    [ "$output" = $'off blur\nrefresh 165 60\nrefresh failed 60' ]
    [ "$(cat "$TOGGLE")" = "$HEADER
hl.config({ decoration = { blur = { enabled = false } } })" ]
    [ "$(reloads)" -eq 2 ]
}

@test "a refused mode with nothing else leaves no toggle file" {
    HYPRCTL_REFUSE_MODE=1 effects saver refresh=60
    [ "$status" -eq 0 ]
    [ "$output" = $'refresh 165 60\nrefresh failed 60' ]
    [ ! -e "$TOGGLE" ]
    [ "$(reloads)" -eq 2 ]
}

@test "a laptop screen that mirrors another is left alone" {
    HYPRCTL_MONITORS='[{"name": "eDP-1", "width": 2560, "height": 1600, "refreshRate": 165, "mirrorOf": "DP-1",
        "availableModes": ["2560x1600@165.00Hz", "2560x1600@60.00Hz"]}]' effects saver refresh=60
    [ "$status" -eq 0 ]
    [ "$output" = "refresh mirrored" ]
    [ ! -e "$TOGGLE" ]
}

@test "without XDG_RUNTIME_DIR nothing runs, and /tmp is not used instead" {
    effects saver animations
    [ "$status" -eq 0 ]
    unset XDG_RUNTIME_DIR
    effects normal
    [ "$status" -eq 1 ]
    [ "$output" = "error: no private runtime directory in XDG_RUNTIME_DIR" ]
    [ -f "$TOGGLE" ]
    [ "$(reloads)" -eq 1 ]
}

@test "a runtime directory others can write to is refused" {
    chmod 777 "$XDG_RUNTIME_DIR"
    effects saver dim=30
    [ "$status" -eq 1 ]
    [ "$output" = "error: no private runtime directory in XDG_RUNTIME_DIR" ]
    [ "$(brightness)" -eq 800 ]
    chmod 700 "$XDG_RUNTIME_DIR"
    effects saver dim=30
    [ "$status" -eq 0 ]
}

@test "a symlinked runtime directory is refused" {
    mkdir "$BATS_TEST_TMPDIR/elsewhere"
    ln -s "$BATS_TEST_TMPDIR/elsewhere" "$BATS_TEST_TMPDIR/link"
    XDG_RUNTIME_DIR="$BATS_TEST_TMPDIR/link" effects saver dim=30
    [ "$status" -eq 1 ]
    [ "$output" = "error: no private runtime directory in XDG_RUNTIME_DIR" ]
}

@test "code hidden in the brightness state never runs" {
    # Bash arithmetic runs a command substitution in an array subscript.
    # shellcheck disable=SC2016 # it must reach the script unexpanded
    payload='a[$(touch "$BATS_TEST_TMPDIR/ran")]'
    for state in "panel $payload 300" "panel 800 $payload"; do
        for mode in saver normal; do
            echo "$state" >"$STATE"
            if [[ $mode == saver ]]; then effects saver dim=30; else effects normal; fi
            [ "$status" -eq 1 ]
            [ "$output" = "error: removed an invalid brightness state file" ]
            [ ! -e "$STATE" ]
            [ ! -e "$BATS_TEST_TMPDIR/ran" ]
        done
    done
    [ "$(brightness)" -eq 800 ]
}

@test "a brightness state that is not plain numbers is removed" {
    for state in "panel 0800 300" "panel 800 1234567890" "panel 800" "pa/nel 800 300" "panel -1 300" ""; do
        echo "$state" >"$STATE"
        effects normal
        [ "$status" -eq 1 ]
        [ "$output" = "error: removed an invalid brightness state file" ]
        [ ! -e "$STATE" ]
    done
    [ "$(brightness)" -eq 800 ]
}

@test "a symlinked brightness state is removed, not followed" {
    echo "panel 800 300" >"$BATS_TEST_TMPDIR/target"
    ln -s "$BATS_TEST_TMPDIR/target" "$STATE"
    effects normal
    [ "$status" -eq 1 ]
    [ "$output" = "error: removed an invalid brightness state file" ]
    [ ! -L "$STATE" ]
    [ "$(cat "$BATS_TEST_TMPDIR/target")" = "panel 800 300" ]
}

@test "a backlight with a maximum of 0 counts as none" {
    BRIGHTNESS_MAX=0 effects saver dim=30
    [ "$status" -eq 0 ]
    [ "$output" = "no backlight" ]
    [ ! -e "$STATE" ]
}

@test "dim never turns the backlight off, even with few levels" {
    # 10% of 4 levels rounds to 0.
    echo 4 >"$BRIGHTNESS_FILE"
    BRIGHTNESS_MAX=4 effects saver dim=10
    [ "$status" -eq 0 ]
    [ "$output" = "dimmed 100 25" ]
    [ "$(brightness)" -eq 1 ]
}

@test "Service.qml parses every line effects.sh prints" {
    # Each literal prefix effects.sh echoes must be a string Service.qml's reportRun matches.
    local prefix missing=""
    while IFS= read -r prefix; do
        [[ -z $prefix ]] && continue
        grep -qF "\"$prefix\"" "$REPO/Service.qml" || missing+=" ${prefix@Q}"
    done < <(grep -o 'echo "[^"$]*' "$REPO/effects.sh" | sed 's/^echo "//' | sort -u)
    [ -z "$missing" ] || {
        echo "not parsed by Service.qml:$missing"
        false
    }
}

@test "switched is kept in the runtime directory" {
    effects switched
    [ "$output" = "switched 0" ]
    effects switched 1
    [ "$output" = "switched 1" ]
    effects switched
    [ "$output" = "switched 1" ]
    effects switched 0
    [ "$output" = "switched 0" ]
    effects switched
    [ "$output" = "switched 0" ]
    [ ! -e "$XDG_RUNTIME_DIR/seaglenet-power-saver.switched" ]
    [ "$(reloads)" -eq 0 ]
}

@test "a symlinked switched marker is an error, and replaced, not followed" {
    echo 1 >"$BATS_TEST_TMPDIR/target"
    ln -s "$BATS_TEST_TMPDIR/target" "$XDG_RUNTIME_DIR/seaglenet-power-saver.switched"
    effects switched
    [ "$status" -eq 1 ]
    [[ $output == "error: "*"is not a plain file of ours" ]]
    [ -L "$XDG_RUNTIME_DIR/seaglenet-power-saver.switched" ]
    effects switched 1
    [ "$(cat "$BATS_TEST_TMPDIR/target")" = 1 ]
    [ -f "$XDG_RUNTIME_DIR/seaglenet-power-saver.switched" ]
    [ ! -L "$XDG_RUNTIME_DIR/seaglenet-power-saver.switched" ]
}

@test "a switched marker holding anything but 1 is an error, not unset" {
    for value in "" 0 x 11; do
        printf %s "$value" >"$XDG_RUNTIME_DIR/seaglenet-power-saver.switched"
        effects switched
        [ "$status" -eq 1 ]
        [[ $output == "error: invalid switched marker"* ]]
    done
}

@test "only the start of a large switched marker is read" {
    {
        echo 1
        head -c 1000000 /dev/zero
    } >"$XDG_RUNTIME_DIR/seaglenet-power-saver.switched"
    effects switched
    [ "$output" = "switched 1" ]
}

@test "an unreadable switched marker is an error" {
    [ "$(id -u)" -ne 0 ] || skip "root reads any file"
    echo 1 >"$XDG_RUNTIME_DIR/seaglenet-power-saver.switched"
    chmod 000 "$XDG_RUNTIME_DIR/seaglenet-power-saver.switched"
    effects switched
    [ "$status" -eq 1 ]
    [[ $output == "error: could not read "* ]]
}

@test "a switched marker that cannot be removed is an error, with no value" {
    mkdir "$XDG_RUNTIME_DIR/seaglenet-power-saver.switched"
    touch "$XDG_RUNTIME_DIR/seaglenet-power-saver.switched/keep"
    effects switched
    [ "$status" -eq 1 ]
    [[ $output == "error: "*"is not a plain file of ours" ]]
    effects switched 1
    [ "$status" -eq 1 ]
    [[ $output != *"switched 1"* ]]
}

@test "a lock file that is a symlink or not a plain file is refused" {
    ln -s "$BATS_TEST_TMPDIR/target" "$XDG_RUNTIME_DIR/seaglenet-power-saver.lock"
    effects normal
    [ "$status" -eq 1 ]
    [[ $output == "error: "*"is not a plain file of ours" ]]
    [ ! -e "$BATS_TEST_TMPDIR/target" ]
    rm "$XDG_RUNTIME_DIR/seaglenet-power-saver.lock"
    mkfifo "$XDG_RUNTIME_DIR/seaglenet-power-saver.lock"
    effects normal
    [ "$status" -eq 1 ]
}

@test "a refused rate after an earlier run puts back that run's file" {
    effects saver blur
    before=$(<"$TOGGLE")
    HYPRCTL_REFUSE_MODE=1 effects saver blur refresh=60
    [ "$status" -eq 0 ]
    [ "$output" = $'off blur\nrefresh 165 60\nrefresh failed 60' ]
    [ "$(<"$TOGGLE")" = "$before" ]
}

@test "a toggle file that is a symlink or FIFO is left alone, not followed or waited on" {
    mkdir -p "$(dirname "$TOGGLE")"
    echo keep >"$BATS_TEST_TMPDIR/target"
    ln -s "$BATS_TEST_TMPDIR/target" "$TOGGLE"
    effects saver blur
    [ "$status" -eq 1 ]
    [[ $output == *"error: "*"is not a plain file of ours, leaving it alone" ]]
    [ -L "$TOGGLE" ]
    [ "$(cat "$BATS_TEST_TMPDIR/target")" = keep ]
    rm "$TOGGLE"
    mkfifo "$TOGGLE"
    run timeout 10 bash -c "$(<"$REPO/effects.sh")" power-saver normal
    [ "$status" -eq 1 ]
    [ -p "$TOGGLE" ]
}

@test "a power-saver.lua the plugin did not write is left alone" {
    mkdir -p "$(dirname "$TOGGLE")"
    echo "-- mine" >"$TOGGLE"
    for mode in saver normal; do
        effects "$mode" blur
        [ "$status" -eq 1 ]
        [[ $output == *"was not written by this plugin, leaving it alone" ]]
        [ "$(cat "$TOGGLE")" = "-- mine" ]
    done
    [ "$(reloads)" -eq 0 ]
}

@test "a symlinked toggles directory is refused, not written through" {
    mkdir -p "$HOME/.local/state/omarchy" "$BATS_TEST_TMPDIR/elsewhere"
    ln -s "$BATS_TEST_TMPDIR/elsewhere" "$HOME/.local/state/omarchy/toggles"
    effects saver blur
    [ "$status" -eq 1 ]
    [[ $output == *"toggles is a symlink, leaving the toggles alone" ]]
    [ -z "$(ls -A "$BATS_TEST_TMPDIR/elsewhere")" ]
}

@test "the toggles go where Omarchy loads them, under XDG_STATE_HOME" {
    export XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
    effects saver blur
    [ "$status" -eq 0 ]
    [[ $(<"$XDG_STATE_HOME/omarchy/toggles/hypr/power-saver.lua") == "$HEADER"* ]]
    [ ! -e "$TOGGLE" ]
}

@test "opening the lock never truncates it" {
    echo keep >"$XDG_RUNTIME_DIR/seaglenet-power-saver.lock"
    effects normal
    [ "$status" -eq 0 ]
    [ "$(cat "$XDG_RUNTIME_DIR/seaglenet-power-saver.lock")" = keep ]
}
