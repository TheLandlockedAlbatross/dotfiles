#!/bin/bash
# GZ302 Suspend/Resume Hook
# Handles MMC suspend issues, filters wake sources so only the power button
# wakes from suspend, and restores the detachable folio keyboard on resume.
#
# v3.3 - Hibernate aware. The machine kept ending up powered off after a
#   suspend in the bag (three s2idle cycles in two weeks never resumed), so the
#   sleep bind became suspend-then-hibernate (hibernate is off again since
#   11/26; that path only runs while omarchy-toggle-hibernate has it on).
#   systemd runs this hook around
#   each phase with SYSTEMD_SLEEP_ACTION=suspend|hibernate:
#     - timer wake between the phases: do nothing, keep the wake sources off,
#       and arm a watcher that hibernates directly if systemd does not.
#     - resume from hibernate: the power-button IRQ count comes back from the
#       image unchanged, so skip that check or every resume would re-suspend.
#   The deferred re-suspend also tested unit state with `is-active --quiet`,
#   which is false for a running oneshot ("activating"); it now compares the
#   state string.
#
# v3.2 - Disable spurious wake sources during suspend (touchscreen, ITE8353,
#   USB 3-5, thunderbolt, AC adapter, lid) and restore them on resume, so the
#   re-suspend path almost never runs. Every boot since 9/2026 ended in a hung
#   suspend, and 4 of 7 of those were a re-suspend fired ~1s after a spurious
#   wake while amdgpu/cs35l41 were still resuming. The re-suspend now waits 8s
#   for the drivers to settle. Each resume logs hardware sleep residency
#   (last_hw_sleep) and the wake IRQ.
#
# v3.1 - Fixed the re-suspend path.
#   Root cause of prior failures: `systemctl suspend &` was called from the
#   post hook while systemd-suspend.service was STILL ACTIVE (the hook is its
#   child). logind refused it every time with "Action suspend already in
#   progress" (29 of 35 attempts; the rest won the race by luck). A spurious
#   wake therefore woke the machine fully instead of re-suspending it.
#   Now: the re-suspend is handed to a detached transient unit that waits for
#   systemd-suspend.service to deactivate before asking logind again.
#   Also added a wake-loop guard, since a working re-suspend can now loop
#   forever against a persistent wake source, and made the re-suspend path
#   preserve the MMC state file instead of stranding unbound devices.
#
# v3.0 - Rewritten keyboard recovery.
#   Root cause of prior failures: the readiness glob was one directory level
#   too shallow ($dev/*/input/... instead of $dev/*/*/input/...), so it NEVER
#   matched even when the keyboard was fine. The hook therefore concluded the
#   keyboard had failed on EVERY resume and always escalated to a full xHCI
#   controller unbind/rebind. That heavy re-enumeration, fired into the fragile
#   post-resume window (asusd polling + RGB writes to /dev/hidraw*), drove the
#   EC into _QDA AML loop timeouts and left the keyboard dead.
#   Now: only reset when the keyboard is genuinely absent, escalate gently,
#   and never touch a keyboard that already came back. Bounded globs only,
#   never a recursive find on sysfs (symlink cycles hang for minutes).

MMC_DRIVER_PATH="/sys/bus/mmc/drivers/mmcblk"
MMC_STATE_FILE="/run/gz302-mmc-devices"
GPIO_KEYS_WAKEUP="/sys/bus/platform/devices/ACPI0011:00/gpio-keys.1.auto/power/wakeup"
POWER_IRQ_FILE="/run/gz302-power-irq-count"
# GPIO pin 0 = power button, IRQ line 120
POWER_IRQ=120

# Wake-loop guard: more than MAX re-suspends inside WINDOW seconds means a
# wake source is firing repeatedly and re-suspending will never converge.
RESUSPEND_STATE_FILE="/run/gz302-resuspend-state"
RESUSPEND_MAX=4
RESUSPEND_WINDOW=120

# Wake sources disabled for the duration of suspend (restored in post).
# The power button (PNP0C0C / amd_gpio IRQ 120) and RTC stay armed.
WAKE_STATE_FILE="/run/gz302-wake-disabled"
WAKE_DISABLE=(
    /sys/bus/i2c/devices/i2c-ELAN9008:00/power/wakeup
    /sys/bus/i2c/devices/i2c-ITE8353:00/power/wakeup
    /sys/bus/usb/devices/3-5/power/wakeup
    /sys/bus/thunderbolt/devices/0-0/power/wakeup
    /sys/bus/thunderbolt/devices/1-0/power/wakeup
    /sys/bus/thunderbolt/devices/domain0/power/wakeup
    /sys/bus/thunderbolt/devices/domain1/power/wakeup
    /sys/bus/platform/devices/PNP0C0A:00/power/wakeup
    /sys/bus/platform/devices/PNP0C0D:00/power/wakeup
)

disable_wake_sources() {
    local f
    [[ -s "$WAKE_STATE_FILE" ]] && return 0   # already disabled (re-suspend cycle)
    : > "$WAKE_STATE_FILE"
    for f in "${WAKE_DISABLE[@]}"; do
        [[ -w "$f" && "$(<"$f")" == enabled ]] || continue
        echo disabled > "$f" 2>/dev/null && echo "$f" >> "$WAKE_STATE_FILE"
    done
    log "Disabled $(wc -l < "$WAKE_STATE_FILE") wake sources for suspend"
}

restore_wake_sources() {
    local f
    [[ -f "$WAKE_STATE_FILE" ]] || return 0
    while read -r f; do
        [[ -n "$f" && -w "$f" ]] && echo enabled > "$f" 2>/dev/null
    done < "$WAKE_STATE_FILE"
    rm -f "$WAKE_STATE_FILE"
}

log_sleep_stats() {
    local hw irq
    hw=$(cat /sys/power/suspend_stats/last_hw_sleep 2>/dev/null)
    irq=$(cat /sys/power/pm_wakeup_irq 2>/dev/null)
    log "Hardware sleep last cycle: $(( ${hw:-0} / 1000000 ))s (wake irq ${irq:-?})"
}

KBD_VID="0b05"
KBD_PID="1a30"   # GZ302EA folio keyboard/touchpad composite device

log() { logger -t gz302-reset "$*"; }

# Read the power button's cumulative IRQ count across all CPUs.
power_irq_count() {
    awk -v irq="$POWER_IRQ:" '$0 ~ irq {
        for (i=2; i<=NF; i++) if ($i ~ /^[0-9]+$/) s+=$i
        print s; exit
    }' /proc/interrupts
}

# Ask for suspend again, but NOT from inside this hook. We are running as a
# child of systemd-suspend.service, so logind would reject the request with
# "Action suspend already in progress". Spawn a detached transient unit that
# waits for that service to finish, then makes the request.
#
# $1 = what to request afterwards (suspend | hibernate)
# $2 = optional file that must still exist for the request to go ahead
SLEEP_BUSY_FN='
    sleep_busy() {
        local u
        for u in systemd-suspend systemd-hibernate systemd-suspend-then-hibernate systemd-hybrid-sleep; do
            case "$(systemctl is-active "$u.service" 2>/dev/null)" in
                active|activating|deactivating) return 0 ;;
            esac
        done
        return 1
    }
'
schedule_resuspend() {
    /usr/bin/systemd-run --quiet --collect \
        --description="GZ302 deferred re-$1" \
        /bin/bash -c "$SLEEP_BUSY_FN"'
            for i in $(seq 1 1200); do
                sleep_busy || break
                sleep 0.25
            done
            if [[ -n "$2" ]]; then
                [[ -e "$2" ]] || exit 0
                rm -f "$2"
            fi
            sleep 8   # let amdgpu / cs35l41 / USB finish resuming first
            sleep_busy && exit 0
            exec systemctl "$1"
        ' gz302-resleep "$1" "${2:-}"
}

# Resolve the folio keyboard's USB sysfs dir by VID:PID (re-scans each call,
# so it survives re-enumeration). Echoes the path, or nothing if absent.
find_kbd_usb() {
    local d
    for d in /sys/bus/usb/devices/*; do
        [[ -f "$d/idVendor" && -f "$d/idProduct" ]] || continue
        [[ "$(<"$d/idVendor")" == "$KBD_VID" && "$(<"$d/idProduct")" == "$KBD_PID" ]] || continue
        printf '%s\n' "$d"
        return 0
    done
    return 1
}

# Is the TYPING keyboard actually up? Require interface :1.2 (the boot keyboard
# with LEDs) to have a bound input event node. Bounded glob, non-recursive.
# Correct depth: <usbdev>/<iface>/<hiddev>/input/input*/event*
kbd_ready() {
    local dir
    dir="$(find_kbd_usb)" || return 1
    compgen -G "$dir"/*:1.2/*/input/input*/event* >/dev/null 2>&1 && return 0
    # Fallback: any HID interface on the folio exposing an event node.
    compgen -G "$dir"/*/*/input/input*/event* >/dev/null 2>&1
}

# Wait up to $1 tenths of a second for the keyboard to become ready.
wait_kbd_ready() {
    local tenths="$1" i
    for (( i=0; i<tenths; i++ )); do
        kbd_ready && return 0
        sleep 0.1
    done
    return 1
}

# Gentle reset: de-authorize then re-authorize the folio at the host. This
# tears down and re-probes the device without disturbing the whole controller.
reauthorize_kbd() {
    local dir
    dir="$(find_kbd_usb)" || return 1
    log "Re-authorizing folio at $dir"
    echo 0 > "$dir/authorized" 2>/dev/null
    sleep 0.4
    echo 1 > "$dir/authorized" 2>/dev/null
    return 0
}

# Nuclear option, last resort only: rebind the xHCI controller that hosts the
# folio. Disruptive (also re-enumerates N-Key, Wi-Fi/BT companion, webcam).
xhci_rebind() {
    local xhci_dev="0000:c6:00.0"
    local xhci_drv="/sys/bus/pci/drivers/xhci_hcd"
    [[ -e "$xhci_drv/$xhci_dev" ]] || { log "xHCI $xhci_dev not bound; skipping rebind"; return 1; }
    log "LAST RESORT: rebinding xHCI controller $xhci_dev"
    echo "$xhci_dev" > "$xhci_drv/unbind" 2>/dev/null
    sleep 0.6
    echo "$xhci_dev" > "$xhci_drv/bind" 2>/dev/null
    sleep 2
    return 0
}

restore_rgb() {
    [[ -x /usr/local/bin/gz302-rgb-restore ]] || return 0
    log "Restoring RGB settings"
    /usr/local/bin/gz302-rgb-restore 2>&1 | logger -t gz302-rgb-restore || true
}

# $2 is the operation the user asked for; SYSTEMD_SLEEP_ACTION is the phase
# being run now (differs only for suspend-then-hibernate).
SLEEP_OP="${2:-suspend}"
SLEEP_ACTION="${SYSTEMD_SLEEP_ACTION:-$SLEEP_OP}"
STH_PENDING_FILE="/run/gz302-sth-pending"

case "$1" in
    pre)
        # Reaching a hibernate phase means systemd is handling the timer wake.
        [[ "$SLEEP_ACTION" == hibernate ]] && rm -f "$STH_PENDING_FILE"

        # Enable gpio-keys wakeup so the power button can wake from s2idle
        echo enabled > "$GPIO_KEYS_WAKEUP" 2>/dev/null

        # Snapshot power button IRQ count to detect if it caused the wake
        power_irq_count > "$POWER_IRQ_FILE"

        disable_wake_sources

        # Unbind MMC devices before suspend to prevent "Power Off Notify" timeout
        # (fixes: "mmc0: error -110 writing Power Off Notify bit")
        #
        # If the state file is already non-empty we are mid re-suspend cycle:
        # those devices are still unbound from the previous `pre`, and the glob
        # below would no longer see them. Keep the existing list rather than
        # truncating it, or they stay unbound until reboot.
        if [[ -s "$MMC_STATE_FILE" ]]; then
            log "Re-suspend cycle; keeping existing MMC unbind list"
        else
            log "Preparing for suspend, unbinding MMC devices..."
            > "$MMC_STATE_FILE"
            if [[ -d "$MMC_DRIVER_PATH" ]]; then
                for dev in "$MMC_DRIVER_PATH"/mmc*; do
                    [[ -e "$dev" ]] || continue
                    dev_name=$(basename "$dev")
                    if ! mount | grep -q "^/dev/${dev_name}"; then
                        log "Unbinding $dev_name"
                        echo "$dev_name" >> "$MMC_STATE_FILE"
                        echo "$dev_name" > "$MMC_DRIVER_PATH/unbind" 2>/dev/null || true
                    fi
                done
            fi
        fi
        ;;

    post)
        if [[ "$SLEEP_ACTION" == hibernate ]]; then
            # Back from hibernate (or it failed and systemd falls back to
            # suspend). A cold power-on is always the power button, and the
            # IRQ counter is restored from the image, so there is nothing to
            # compare. Go straight to the normal resume work.
            log "Resume from hibernate"
            rm -f "$POWER_IRQ_FILE" "$RESUSPEND_STATE_FILE" "$STH_PENDING_FILE"
        else
            log_sleep_stats
        fi
        # Only the power button should count as a real wake; otherwise re-suspend.
        if [[ -f "$POWER_IRQ_FILE" ]]; then
            old_count=$(<"$POWER_IRQ_FILE")
            new_count=$(power_irq_count)
            rm -f "$POWER_IRQ_FILE"

            if [[ "${new_count:-0}" -le "${old_count:-0}" && "$SLEEP_OP" == suspend-then-hibernate && "$SLEEP_ACTION" == suspend ]]; then
                # Suspend phase of suspend-then-hibernate ended without the
                # power button: normally systemd's hibernate timer. Stay
                # quiet (wake sources remain off, no keyboard or RGB work) and
                # let systemd hibernate. If it does not, because the wake was
                # something else, the watcher hibernates once systemd is done.
                log "Timer wake in suspend-then-hibernate; leaving the machine to hibernate"
                : > "$STH_PENDING_FILE"
                schedule_resuspend hibernate "$STH_PENDING_FILE"
                exit 0
            elif [[ "${new_count:-0}" -le "${old_count:-0}" ]]; then
                # Spurious wake. Decide whether to re-suspend or bail out.
                now=$(date +%s)
                rs_count=0 rs_last=0
                if [[ -f "$RESUSPEND_STATE_FILE" ]]; then
                    read -r rs_count rs_last < "$RESUSPEND_STATE_FILE" || true
                fi
                if (( now - ${rs_last:-0} < RESUSPEND_WINDOW )); then
                    rs_count=$(( ${rs_count:-0} + 1 ))
                else
                    rs_count=1
                fi
                echo "$rs_count $now" > "$RESUSPEND_STATE_FILE"

                if (( rs_count > RESUSPEND_MAX )); then
                    # Something keeps waking us. Re-suspending will not converge,
                    # and looping silently is worse than staying awake, so stop
                    # and fall through to the normal resume path.
                    log "WAKE LOOP: $rs_count spurious wakes within ${RESUSPEND_WINDOW}s. Staying awake."
                    log "WAKE LOOP: irq $(cat /sys/power/pm_wakeup_irq 2>/dev/null); check /sys/bus/*/devices/*/power/wakeup"
                    rm -f "$RESUSPEND_STATE_FILE"
                else
                    log "Wake was not from power button (IRQ $POWER_IRQ: $old_count -> $new_count), re-suspending (attempt $rs_count/$RESUSPEND_MAX)..."
                    # Leave $MMC_STATE_FILE in place: we are going straight back
                    # to sleep and the next `pre` needs that list.
                    schedule_resuspend suspend
                    exit 0
                fi
            else
                log "Wake from power button confirmed (IRQ $POWER_IRQ: $old_count -> $new_count)"
                rm -f "$RESUSPEND_STATE_FILE"
            fi
        fi

        # Tell ~/.local/bin/bag-guard what kind of wake this was. A hibernate
        # resume needed the disk passphrase, so a person is there; a wake from
        # s2idle only needed the power button, which a bag can press.
        echo "$SLEEP_ACTION" > /run/gz302-last-wake

        restore_wake_sources
        log "Resume detected, rebinding MMC and checking folio keyboard..."

        # Rebind MMC devices that were unbound
        if [[ -f "$MMC_STATE_FILE" ]]; then
            while read -r dev_name; do
                [[ -n "$dev_name" ]] || continue
                log "Rebinding $dev_name"
                echo "$dev_name" > "$MMC_DRIVER_PATH/bind" 2>/dev/null || true
            done < "$MMC_STATE_FILE"
            rm -f "$MMC_STATE_FILE"
        fi

        # --- Keyboard recovery: escalate only as far as actually needed ---
        # Give the normal USB resume path a chance first. Do NOT touch the
        # device if it comes back on its own; disturbing a healthy resume is
        # exactly what broke it before.
        if wait_kbd_ready 40; then      # up to 4s
            log "Folio keyboard came back on its own; no reset needed"
        else
            log "Folio keyboard not ready after 4s; trying gentle re-authorize"
            if reauthorize_kbd && wait_kbd_ready 50; then   # up to 5s
                log "Folio keyboard recovered via re-authorize"
            else
                log "Re-authorize insufficient; escalating to xHCI rebind"
                xhci_rebind
                if wait_kbd_ready 60; then                   # up to 6s
                    log "Folio keyboard recovered after xHCI rebind"
                else
                    log "WARNING: folio keyboard STILL not ready after xHCI rebind"
                    # Physical detach/reattach or lid toggle may be required.
                fi
            fi
        fi

        # Restore RGB only after the keyboard has settled, so we are not writing
        # to /dev/hidraw* while the HID stack is mid-probe.
        restore_rgb
        log "Resume hook completed"
        ;;
esac
exit 0
