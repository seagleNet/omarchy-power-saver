#!/usr/bin/env bash
# Turns the power-saver desktop effects on and off for the seaglenet.power-saver
# shell plugin. Service.qml runs it with `bash -c`, from the text it loaded at
# startup, so the cleanup still works while the plugin directory is removed.
#
# `saver <effects...>` writes the toggle file for those effects, `normal`
# removes it; Hyprland is reloaded only when the file changed. Effects the
# running Hyprland has no option for are left out. Prints "off <effect>",
# "skipped <effect>" and "restored" for what it did, and "error: ..." for a
# step that failed, which stops the run.
#
# A `dim=<percent>` argument to `saver` also lowers the built-in panel's
# backlight to that percentage, if it is brighter. The level before is kept in
# a state file, and `normal`, or `saver` without `dim=`, puts it back, unless
# the brightness was changed since. Prints "dimmed <from> <to>",
# "not dimmed <percent>", "brightness restored <percent>",
# "brightness kept <percent>" and "no backlight", percentages without the %.
#
# A `refresh=<hz>` argument to `saver` also puts the built-in panel on the
# fastest refresh rate it offers at its current resolution that is at most
# that, if that is slower than it runs at. Only modes the panel lists are
# used. The rule goes into the toggle file, so removing it restores the rate.
# After the reload it checks that the panel runs at the new rate, and if not
# takes the rule out again. Prints "refresh <from> <to>", "refresh kept <hz>",
# "refresh unsupported <hz>" (no mode that slow), "refresh failed <hz>" (the
# panel did not take it), "refresh restored <hz>", "refresh mirrored" and
# "no laptop screen".
#
# `switched` reads and writes the low-battery switch marker instead, see below;
# it prints "switched 1" or "switched 0", the value read or written.

changed=0
fail() {
    echo "error: $*"
    ((changed)) && hyprctl reload config-only >/dev/null 2>&1
    exit 1
}
# Runs a command quietly; on failure stops with its own error message.
try() {
    local err
    err=$("$@" 2>&1 >/dev/null) || fail "$1 failed: ${err:-exit code $?}"
}
# Every outside command has a deadline, so a hung Hyprland socket or backlight
# driver cannot hold the lock, or the plugin waiting on this run, forever.
hyprctl() {
    timeout 10 hyprctl "$@"
}
brightnessctl() {
    timeout 10 brightnessctl "$@"
}
# Replaces file $1 with the line $2 through a temporary file beside it, so a
# symlink there is replaced rather than followed, and a crash never leaves
# half a file.
replace_file() {
    local tmp
    tmp=$(mktemp "${1%/*}/.seaglenet-power-saver.XXXXXX") || fail "could not create a file beside $1"
    if ! printf '%s\n' "$2" >"$tmp" || ! mv -fT -- "$tmp" "$1"; then
        rm -f "$tmp"
        fail "could not write $1"
    fi
}
supported() {
    ! hyprctl getoption "$1" | grep -q "no such option"
}
# The lock and the brightness state live in the user's own runtime directory,
# and nowhere else: in a shared one such as /tmp another user could create
# them first, and the state is read back into arithmetic.
# Whether $1 is a directory of ours, not a symlink, that no one else can write
# to, so files in it cannot be swapped between a check and their use.
private_dir() {
    local mode=""
    [[ -n $1 && -d $1 && ! -L $1 && -O $1 ]] && mode=$(stat -c %a "$1" 2>/dev/null)
    # Anything but an octal mode without group or other write fails closed.
    if ! [[ $mode =~ ^[0-7]{3,4}$ ]] || ((8#$mode & 8#022)); then
        return 1
    fi
}
runtime=${XDG_RUNTIME_DIR:-}
private_dir "$runtime" || fail "no private runtime directory in XDG_RUNTIME_DIR"
lock="$runtime/seaglenet-power-saver.lock"
# Opening for writing follows a symlink and blocks on a FIFO.
if [[ -L $lock || -e $lock && ! (-f $lock && -O $lock) ]]; then
    fail "$lock is not a plain file of ours"
fi
# Appending, so the open never truncates a file, even one swapped in meanwhile.
exec 9>>"$lock" || fail "could not open the lock file"
flock -w 30 9 || fail "could not take the lock within 30 seconds"
brightness_state="$runtime/seaglenet-power-saver.brightness"
# `switched` prints whether the low-battery switch already happened this
# discharge, `switched 1` or `switched 0` sets it. At most two bytes of the
# marker are read. A marker that cannot be read, or holds anything but 1, or is
# a symlink or a file not ours, is an error and is kept, so Service.qml does
# not switch again; `switched 0` and `switched 1` replace it.
if [[ $1 == switched ]]; then
    marker="$runtime/seaglenet-power-saver.switched"
    case ${2-} in
    "")
        if [[ -e $marker || -L $marker ]]; then
            [[ -f $marker && ! -L $marker && -O $marker ]] || fail "$marker is not a plain file of ours"
            value=$(head -c 2 -- "$marker" 2>/dev/null) || fail "could not read $marker"
            [[ $value == 1 ]] || fail "invalid switched marker ${value@Q}"
            echo "switched 1"
        else
            echo "switched 0"
        fi
        ;;
    1)
        replace_file "$marker" 1
        echo "switched 1"
        ;;
    0)
        try rm -f "$marker"
        echo "switched 0"
        ;;
    *) fail "invalid switched value ${2@Q}, expected 0 or 1" ;;
    esac
    exit 0
fi
# Prints the raw current and maximum brightness of a backlight device, or
# fails unless both are plain decimals, since they go into arithmetic.
read_brightness() {
    brightnessctl -m -d "$1" 2>/dev/null | awk -F, '
        $3 ~ /^(0|[1-9][0-9]{0,8})$/ && $5 ~ /^[1-9][0-9]{0,8}$/ { print $3, $5; found = 1 }
        END { exit !found }'
}
# Reads the state file into the caller's device, saved and set. Its values go
# into arithmetic, which would run code hidden in them, so a file that is not
# a plain one of ours holding a device name and two plain decimals is removed.
read_state() {
    if [[ -f $brightness_state && ! -L $brightness_state && -O $brightness_state ]]; then
        read -r -n 200 device saved set <"$brightness_state"
        [[ $device =~ ^[A-Za-z0-9._:-]{1,64}$ && $saved =~ ^(0|[1-9][0-9]{0,8})$ && $set =~ ^(0|[1-9][0-9]{0,8})$ ]] && return 0
    fi
    rm -f "$brightness_state"
    fail "removed an invalid brightness state file"
}
percent() {
    echo $((($1 * 100 + $2 / 2) / $2))
}
# Lowers the backlight to $1 percent of its maximum, never raising it. The
# state file holds the device, the level before dimming and the level set.
dim_screen() {
    local device saved set current max target
    if [[ -e $brightness_state || -L $brightness_state ]]; then
        read_state
        read -r current max < <(read_brightness "$device") || fail "could not read the brightness of $device"
        if [[ $current != "$set" ]]; then
            echo "brightness kept $(percent "$current" "$max")"
            return
        fi
    else
        device=$(timeout 10 omarchy-hw-display 2>/dev/null) || device=""
        if [[ -z $device ]] || ! read -r current max < <(read_brightness "$device"); then
            echo "no backlight"
            return
        fi
        saved=$current
    fi
    target=$(((max * $1 + 50) / 100))
    ((target < 1)) && target=1
    ((target > saved)) && target=$saved
    if ((target != current)); then
        try brightnessctl -q -d "$device" set "$target"
        # Read back, since a driver may round the level it was given.
        read -r current max < <(read_brightness "$device") || fail "could not read the brightness of $device"
    fi
    replace_file "$brightness_state" "$device $saved $current"
    if ((current < saved)); then
        echo "dimmed $(percent "$saved" "$max") $(percent "$current" "$max")"
    else
        echo "not dimmed $(percent "$current" "$max")"
    fi
}
# Puts back the level from before dimming, if the brightness is still the one
# dim_screen set.
restore_brightness() {
    local device saved set current max
    [[ -e $brightness_state || -L $brightness_state ]] || return 0
    read_state
    if read -r current max < <(read_brightness "$device"); then
        if [[ $current != "$set" ]]; then
            echo "brightness kept $(percent "$current" "$max")"
        elif [[ $saved != "$set" ]]; then
            try brightnessctl -q -d "$device" set "$saved"
            echo "brightness restored $(percent "$saved" "$max")"
        fi
    fi
    try rm -f "$brightness_state"
}
# Sets $refresh_rule to the Lua that lowers the laptop screen to the fastest
# mode at its current size of at most $1 Hz, and $refresh_name and
# $refresh_target to the screen and that rate. While a rule from an earlier run is in
# place the screen runs at that rule's rate, so the rate from before is taken
# from the rule's comment instead.
lower_refresh() {
    local json info name size current best mirror
    json=$(hyprctl monitors -j) || fail "hyprctl monitors failed"
    info=$(jq -r --argjson max "$1" '
        [.[] | select(.name | test("^(eDP|LVDS|DSI)-"))][0] // empty
        | "\(.width)x\(.height)" as $size
        | [.name, $size, (.refreshRate * 100 | round / 100), (.mirrorOf // "none"),
            ([.availableModes[]
                | capture("^(?<size>[0-9]+x[0-9]+)@(?<rate>[0-9.]+)Hz$")
                | select(.size == $size)
                | .rate | tonumber
                | select(. <= $max + 0.5)]
                | max // 0 | . * 100 | round / 100)]
        | @tsv' <<<"$json") || fail "could not read the monitors"
    if [[ -z $info ]]; then
        echo "no laptop screen"
        return
    fi
    IFS=$'\t' read -r name size current mirror best <<<"$info"
    if [[ $mirror != none ]]; then
        echo "refresh mirrored"
        return
    fi
    # The name and size are written into Lua that Hyprland runs.
    [[ $name =~ ^[A-Za-z0-9._-]+$ ]] || fail "refusing the unsafe monitor name ${name@Q}"
    [[ $size =~ ^[0-9]+x[0-9]+$ ]] || fail "unexpected monitor size ${size@Q}"
    [[ -n $previous_rate ]] && current=$previous_rate
    if [[ $best == 0 ]]; then
        echo "refresh unsupported $1"
    elif awk -v best="$best" -v current="$current" 'BEGIN { exit !(best < current - 0.5) }'; then
        refresh_rule="local power_saver_monitor = { output = \"$name\", mode = \"$size@$best\" } -- refresh rate was $current$nl"
        refresh_rule+="hl.monitor(power_saver_monitor)$nl"
        refresh_rule+="-- Again once the config is loaded, since the monitor panel's saved modes apply after this file.$nl"
        refresh_rule+="hl.on(\"config.reloaded\", function() hl.monitor(power_saver_monitor) end)$nl"
        refresh_name=$name refresh_target=$best
        echo "refresh $current $best"
    elif [[ -z $previous_rate ]]; then
        echo "refresh kept $current"
    fi
}
# Whether $refresh_name runs at $refresh_target Hz, waiting up to two seconds
# for the mode to be set.
refresh_applied() {
    local i
    for ((i = 0; i < 20; i++)); do
        hyprctl monitors -j 2>/dev/null | jq -e --arg name "$refresh_name" --argjson rate "$refresh_target" \
            'any(.[]; .name == $name and ((.refreshRate - $rate) | fabs) < 0.5)' >/dev/null && return 0
        sleep 0.1
    done
    return 1
}
# Writes $1 after the header to the toggle file, or removes the file when $1
# is empty, and sets $changed when that changed it.
write_toggle() {
    local text="$header$nl$1"
    if [[ -n $1 ]]; then
        if [[ $toggle_text$nl != "$text" ]]; then
            # Hyprland only loads *.lua, so it never sees the temporary file.
            replace_file "$file" "${text%"$nl"}"
            toggle_text=${text%"$nl"}
            changed=1
        fi
    elif [[ -f $file ]]; then
        try rm -f "$file"
        toggle_text=""
        changed=1
    fi
}
printf -v nl "\n"
header="-- Written by the seaglenet.power-saver shell plugin while power-saver is active."
# Where Omarchy loads toggles from. Every toggle write and removal happens from
# inside it, entered one real directory at a time, so a symlinked omarchy,
# toggles or hypr directory cannot send them elsewhere.
toggles="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/toggles/hypr"
state=${toggles%/omarchy/toggles/hypr}
try mkdir -p -- "$state"
cd -P -- "$state" || fail "could not enter $state"
for part in omarchy toggles hypr; do
    [[ -L $part ]] && fail "$PWD/$part is a symlink, leaving the toggles alone"
    [[ -d $part ]] || try mkdir -m 755 -- "$part"
    cd -- "$part" || fail "could not enter $PWD/$part"
done
private_dir "$PWD" || fail "$toggles is not a directory only we can write to"
file=./power-saver.lua
mode=$1
shift
content=""
dim=""
refresh=""
refresh_rule=""
refresh_name=""
refresh_target=""
# Only a plain file of ours that this plugin wrote is ever replaced or removed,
# and read up to 64 KiB; anything else there is left alone.
toggle_text=""
if [[ -e $file || -L $file ]]; then
    [[ -f $file && ! -L $file && -O $file ]] || fail "$toggles/power-saver.lua is not a plain file of ours, leaving it alone"
    toggle_text=$(head -c 65536 -- "$file") || fail "could not read $toggles/power-saver.lua"
    [[ $toggle_text == "$header" || $toggle_text == "$header$nl"* ]] || fail "$toggles/power-saver.lua was not written by this plugin, leaving it alone"
fi
# The rate from before the rule an earlier run wrote, from its comment.
previous_rate=""
rate_comment=" -- refresh rate was ([0-9.]+)"
if [[ $toggle_text =~ $rate_comment ]]; then
    previous_rate=${BASH_REMATCH[1]}
fi
if [[ $mode == saver ]]; then
    for effect in "$@"; do
        option="" line=""
        case $effect in
        dim=*)
            dim=${effect#dim=}
            if ! [[ $dim =~ ^[1-9][0-9]{1,2}$ ]] || ((dim > 100)); then
                fail "invalid dim level ${dim@Q}, expected 10 to 100"
            fi
            continue
            ;;
        refresh=*)
            refresh=${effect#refresh=}
            if ! [[ $refresh =~ ^[1-9][0-9]{1,3}$ ]] || ((refresh < 30 || refresh > 1000)); then
                fail "invalid refresh rate ${refresh@Q}, expected 30 to 1000"
            fi
            continue
            ;;
        animations) option=animations.enabled line="hl.config({ animations = { enabled = false } })" ;;
        blur) option=decoration.blur.enabled line="hl.config({ decoration = { blur = { enabled = false } } })" ;;
        shadows) option=decoration.shadow.enabled line="hl.config({ decoration = { shadow = { enabled = false } } })" ;;
        glow) option=decoration.glow.enabled line="hl.config({ decoration = { glow = { enabled = false } } })" ;;
        motionBlur) option=decoration.motion_blur.enabled line="hl.config({ decoration = { motion_blur = { enabled = false } } })" ;;
        wobble) option=decoration.wobble.enabled line="hl.config({ decoration = { wobble = { enabled = false } } })" ;;
        transparency) line="o.window({ tag = \"transparent-window\" }, { opacity = \"1 1\" })" ;;
        *) fail "unknown effect $effect" ;;
        esac
        if [[ -n $option ]] && ! supported "$option"; then
            echo "skipped $effect"
            continue
        fi
        content+="$line$nl"
        echo "off $effect"
    done
    [[ -n $refresh ]] && lower_refresh "$refresh"
fi
[[ -n $previous_rate && -z $refresh_rule ]] && echo "refresh restored $previous_rate"
[[ -z $content$refresh_rule && -f $file ]] && echo "restored"
write_toggle "$content$refresh_rule"
if ((changed)); then
    try hyprctl reload config-only
    changed=0
    # A mode the panel lists but does not take must not stay in place.
    if [[ -n $refresh_rule ]] && ! refresh_applied; then
        write_toggle "$content"
        try hyprctl reload config-only
        changed=0
        echo "refresh failed $refresh_target"
    fi
fi
if [[ -n $dim ]]; then
    dim_screen "$dim"
else
    restore_brightness
fi
exit 0
