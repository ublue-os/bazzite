%post --erroronfail --nochroot --interpreter=/bin/bash --log=/tmp/anacoda_custom_logs/set-vconsole-keymap.log
# The bootc Kickstart command does not appear to configure the LUKS prompt keymap yet.
# https://github.com/get-aurora-dev/iso/issues/131
set -euo pipefail

vconsole_conf=/mnt/sysroot/etc/vconsole.conf
if [[ ! -e "$vconsole_conf" ]]; then
    echo "No $vconsole_conf; skipping keymap kernel argument."
    exit 0
fi

KEYMAP=
source "$vconsole_conf"
if [[ -z "$KEYMAP" ]]; then
    echo "No KEYMAP set in $vconsole_conf; skipping keymap kernel argument."
    exit 0
fi

# bootc leaves the physical root and its boot filesystem read-only.
mounts=$(findmnt -rn -o TARGET,OPTIONS -R /mnt/sysimage)
ro_mounts=()
while read -r target options; do
    if [[ ",$options," == *,ro,* ]]; then
        ro_mounts+=("$target")
    fi
done <<< "$mounts"

restore_ro() {
    local status=$? target
    trap - EXIT
    for target in "${ro_mounts[@]}"; do
        if ! mount -o remount,ro "$target"; then
            echo "Failed to remount $target read-only" >&2
            status=1
        fi
    done
    exit "$status"
}
trap restore_ro EXIT

for target in "${ro_mounts[@]}"; do
    mount -o remount,rw "$target"
done

ostree admin --sysroot=/mnt/sysimage instutil set-kargs --merge "vconsole.keymap=$KEYMAP"
%end
