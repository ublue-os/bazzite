# Fish version of /etc/profile.d/verify_motd.sh, which fish doesn't read.
# Warn in interactive shells when the system runs an unsigned official image.
if status is-interactive; and test -e /ostree; and test -e /sysroot
    set -l current_ref (rpm-ostree status --json 2>/dev/null | jq -r '.deployments[0]["container-image-reference"] // empty')
    if string match -q '*ostree-unverified-registry*' -- "$current_ref"; and string match -q '*ghcr.io/ublue-os/*' -- "$current_ref"
        echo -e "\n\033[0;31m\033[1m[!] SECURITY WARNING: Unverified System Image Detected\033[0m"
        echo -e "\033[0;31m    Your system is running on an unsigned official image."
        echo -e "    This prevents automatic updates and verification.\033[0m"
        echo -e "\n    To fix this, run: \033[1mujust verify-image\033[0m\n"
    end
end
