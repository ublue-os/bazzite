# Check whether this system meets the requirements of Easy Anti-Cheat Linux v2 (Fortnite and other EAC v2 games)
[group("gaming")]
check-anticheat:
    #!/usr/bin/pkexec /usr/bin/bash
    set -uo pipefail
    source /usr/lib/ujust/ujust.sh

    # Requirements, and the signing keys EAC Linux v2 treats as well-known, come from:
    REQUIREMENTS_URL="https://onlineservices.epicgames.com/news/introducing-easy-anti-cheat-linux-v2"
    WELL_KNOWN_KEYS='Canonical Ltd\. Master Certificate Authority|Fedora Secure Boot CA|Universal Blue|Debian Secure Boot CA|openSUSE Secure Boot CA|SUSE Linux Enterprise Secure Boot CA|Rocky Linux Secure Boot Root CA|Microsoft (Corporation )?UEFI CA|AlmaLinux Secure Boot CA'

    PASSED=0
    FAILED=0
    SKIPPED=0
    pass() {
        printf '%s[PASS]%s %s\n' "${green}${bold}" "${normal}" "$1"
        [[ -n ${2:-} ]] && printf '       %s\n' "$2"
        PASSED=$((PASSED + 1))
    }
    fail() {
        printf '%s[FAIL]%s %s\n' "${red}${bold}" "${normal}" "$1"
        [[ -n ${2:-} ]] && printf '       %s\n' "$2"
        FAILED=$((FAILED + 1))
    }
    skip() {
        printf '%s[SKIP]%s %s\n' "${yellow}${bold}" "${normal}" "$1"
        [[ -n ${2:-} ]] && printf '       %s\n' "$2"
        SKIPPED=$((SKIPPED + 1))
    }

    CMDLINE=()
    read -ra CMDLINE </proc/cmdline
    has_karg() {
        local arg
        for arg in "${CMDLINE[@]}"; do
            [[ $arg == "$1" ]] && return 0
        done
        return 1
    }

    SYS_VENDOR=$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null)
    CHASSIS=$(cat /sys/class/dmi/id/chassis_type 2>/dev/null)
    HANDHELD=0
    # SMBIOS chassis types 30-32 are tablet, convertible and detachable, which is how handhelds report
    [[ $SYS_VENDOR == Valve || $CHASSIS =~ ^3[012]$ ]] && HANDHELD=1

    SB_STATE=$(mokutil --sb-state 2>&1)
    SECURE_BOOT=0
    [[ $SB_STATE == *"SecureBoot enabled"* && $SB_STATE != *"validation is disabled"* ]] && SECURE_BOOT=1
    KERNEL="/usr/lib/modules/$(uname -r)/vmlinuz"

    echo "${bold}Easy Anti-Cheat Linux v2 readiness check${normal}"
    echo "Requirements: ${REQUIREMENTS_URL}"
    echo

    # Every NVIDIA image (nvidia, nvidia-open, deck-nvidia, dx-nvidia) has nvidia in its name
    IMAGE_NAME=$(jq -r '."image-name"' /usr/share/ublue-os/image-info.json 2>/dev/null)
    if [[ $IMAGE_NAME == *nvidia* ]]; then
        printf '%s[WARN]%s %s\n\n' "${yellow}${bold}" "${normal}" "There are known issues with NVIDIA systems."
    fi

    if /usr/libexec/hwsupport/valve-hardware; then
        fail "Supported hardware" "This device's firmware doesn't fully support Secure Boot yet. Do not enable it, as it can stop the device from booting. Contact the manufacturer about a firmware update."
        exit 0
    fi

    # 1. Secure Boot, booted only with well-known keys
    if (( SECURE_BOOT )); then
        pass "Secure Boot enabled"
    else
        fail "Secure Boot enabled" "Enable Secure Boot in your BIOS (mokutil says: ${SB_STATE//$'\n'/ })"
        # Bazzite's kernel is only signed with its own key, so shim won't boot it until that key is enrolled
        printf '       %s\n' "Before you turn it on, run 'ujust enroll-secure-boot-key' and reboot to enroll Bazzite's key, or this system won't boot."
        printf '       %s\n' "Follow this guide to set it up: https://docs.bazzite.gg/General/Installation_Guide/secure_boot/"
    fi

    MOK_DIR=$(mktemp -d)
    trap 'rm -rf "$MOK_DIR"' EXIT
    # mokutil exits 0 when no keys are enrolled, and nonzero only when it can't read them
    MOK_ERR=$(cd "$MOK_DIR" && mokutil --export 2>&1 >/dev/null)
    MOK_STATUS=$?
    UNKNOWN_MOKS=()
    for der in "$MOK_DIR"/MOK-*.der; do
        [[ -e $der ]] || continue
        CERT=$(openssl x509 -inform DER -in "$der" -noout -subject -issuer 2>/dev/null)
        grep -Eq "$WELL_KNOWN_KEYS" <<<"$CERT" || UNKNOWN_MOKS+=("$der")
    done
    if (( MOK_STATUS )); then
        fail "Only well-known Machine Owner Keys" "Couldn't read the enrolled keys (mokutil says: ${MOK_ERR//$'\n'/ })"
    elif (( ${#UNKNOWN_MOKS[@]} )); then
        # Never suggest deleting a key that the kernel, an EFI binary or a loaded module depends on
        cert_cn() {
            openssl x509 -inform DER -in "$1" -noout "$2" -nameopt multiline,utf8,-esc_msb 2>/dev/null | sed -n 's/^ *commonName *= *//p' | head -n1
        }
        ESP_DIR=/boot/efi/EFI
        mapfile -t BOOT_FILES < <(find "$ESP_DIR" -type f -iname '*.efi' 2>/dev/null)
        BOOT_READABLE=1
        [[ ${#BOOT_FILES[@]} -gt 0 && -r $KERNEL ]] || BOOT_READABLE=0
        BOOT_FILES+=("$KERNEL")
        declare -A SIGNED_MODULES=()
        while read -r mod _; do
            SIGNER=$(modinfo -F signer "$mod" 2>/dev/null)
            [[ -n $SIGNER ]] && SIGNED_MODULES[$SIGNER]+=" $mod"
        done </proc/modules

        # BOOT and fedora are this system's ESP folders, plus whichever entry the firmware booted, which may chainload them.
        # If that's unknown, treat every folder as ours
        EFI_ENTRIES=$(efibootmgr 2>/dev/null)
        BOOT_CURRENT=$(sed -n 's/^BootCurrent: //p' <<<"$EFI_ENTRIES")
        CURRENT_ENTRY=""
        if [[ -n $BOOT_CURRENT ]]; then
            CURRENT_ENTRY=$(grep -E "^Boot${BOOT_CURRENT}[* ]" <<<"$EFI_ENTRIES" | grep -oiE '\\EFI\\[^\\]+' | head -n1)
            CURRENT_ENTRY=${CURRENT_ENTRY##*\\}
        fi

        KEY_LINES=()
        SAFE_KEYS=""
        SAFE_FILES=()
        OTHER_FILES=()
        for der in "${UNKNOWN_MOKS[@]}"; do
            FILE=${der##*/}
            NAME=$(cert_cn "$der" -subject)
            ISSUER=$(cert_cn "$der" -issuer)
            KEY="'${NAME:-unnamed}' (${FILE})"
            DN=$(openssl x509 -inform DER -in "$der" -noout -subject -nameopt compat 2>/dev/null)
            DN=${DN#subject=}
            if [[ -z $DN ]]; then
                KEY_LINES+=("${KEY}. It couldn't be read, so this system may need it to boot and it cannot be deleted.")
                continue
            fi
            SIGNS_KERNEL=0
            SIGNS_BOOTLOADER=0
            declare -A OTHER_ENTRIES=()
            for file in "${BOOT_FILES[@]}"; do
                # Not sbverify --cert, which accepts any key for binaries that embed a certificate chain, like shim
                sbverify --list "$file" 2>/dev/null | sed -E 's/^ *(- )?((subject|issuer): *)?//' | grep -Fx -- "$DN" >/dev/null || continue
                ENTRY=${file#"$ESP_DIR"/}
                ENTRY=${ENTRY%%/*}
                if [[ $file == "$KERNEL" ]]; then
                    SIGNS_KERNEL=1
                elif [[ -z $CURRENT_ENTRY || ${ENTRY,,} == "${CURRENT_ENTRY,,}" || ${ENTRY,,} =~ ^(boot|fedora)$ ]]; then
                    SIGNS_BOOTLOADER=1
                else
                    OTHER_ENTRIES[$ENTRY]=1
                fi
            done
            # modinfo reports a module's signer by the issuer of its certificate, so check both names
            DRIVERS=""
            [[ -n $NAME ]] && DRIVERS=${SIGNED_MODULES[$NAME]:-}
            [[ -n $ISSUER && $ISSUER != "$NAME" ]] && DRIVERS+=${SIGNED_MODULES[$ISSUER]:-}

            if (( SIGNS_KERNEL || SIGNS_BOOTLOADER )); then
                USES=()
                (( SIGNS_KERNEL )) && USES+=("the running kernel")
                (( SIGNS_BOOTLOADER )) && USES+=("this system's bootloader")
                [[ -n $DRIVERS ]] && USES+=("these drivers:${DRIVERS}")
                SIGNS=${USES[0]}
                (( ${#USES[@]} == 3 )) && SIGNS+=", ${USES[1]}"
                (( ${#USES[@]} > 1 )) && SIGNS+=" and ${USES[-1]}"
                KEY_LINES+=("${KEY}. It signs ${SIGNS}. This system may not boot without it, so it cannot be deleted.")
            elif [[ -n $DRIVERS ]]; then
                KEY_LINES+=("${KEY}. It signs these drivers, which won't load without it, so it cannot be deleted:${DRIVERS}.")
            elif (( ! BOOT_READABLE )); then
                KEY_LINES+=("${KEY}. Couldn't read the kernel and the EFI binaries in /boot/efi, so this system may need it to boot. Check what it signs before deleting it.")
            elif (( ${#OTHER_ENTRIES[@]} )); then
                KEY_LINES+=("${KEY}. It signs the bootloader for another boot entry (${!OTHER_ENTRIES[*]}). This system doesn't need it, but only delete it if you no longer use that entry.")
                OTHER_FILES+=("$FILE")
            else
                SAFE_KEYS+="${SAFE_KEYS:+, }${KEY}"
                SAFE_FILES+=("$FILE")
            fi
        done

        fail "Only well-known Machine Owner Keys"
        for line in "${KEY_LINES[@]}"; do
            printf '       %s\n' "Not well-known: ${line}"
        done
        EXPORT="run 'mokutil --export' in an empty directory"
        if (( ${#SAFE_FILES[@]} )); then
            THESE="These keys are"
            IT=them
            if (( ${#SAFE_FILES[@]} == 1 )); then
                THESE="This key is"
                IT=it
            fi
            printf '       %s\n' "Not well-known: ${SAFE_KEYS}. ${THESE} not used by the running kernel, any boot entry on this drive or any loaded driver, and may be safely deleted."
            printf '       %s\n' "To delete ${IT}, ${EXPORT}, then 'sudo mokutil --delete ${SAFE_FILES[*]}'.${OTHER_FILES[*]:+ Add ${OTHER_FILES[*]} for any boot entry you no longer use.}"
        elif (( ${#OTHER_FILES[@]} == 1 )); then
            printf '       %s\n' "If you no longer use that entry, ${EXPORT}, then 'sudo mokutil --delete ${OTHER_FILES[0]}'."
        elif (( ${#OTHER_FILES[@]} )); then
            printf '       %s\n' "For any of those entries you no longer use, ${EXPORT}, then 'sudo mokutil --delete' with its key: ${OTHER_FILES[*]}."
        fi
        if (( ${#SAFE_FILES[@]} + ${#OTHER_FILES[@]} )); then
            printf '       %s\n' "If asked for a password, use 'universalblue'. At next reboot, select 'Delete MOK' in the mokutil UEFI menu and enter 'universalblue' again."
        fi
    else
        pass "Only well-known Machine Owner Keys"
    fi

    # 2. TPM 2.0
    if [[ $(cat /sys/class/tpm/tpm0/tpm_version_major 2>/dev/null) == 2 ]]; then
        pass "TPM 2.0"
    elif [[ -e /sys/class/tpm/tpm0 ]]; then
        fail "TPM 2.0" "Found a TPM, but it isn't version 2.0"
    else
        fail "TPM 2.0" "No TPM found. Enable it in your BIOS (often called fTPM, PTT or Security Device)"
    fi

    # 3. Measured boot
    EVENT_LOG=/sys/kernel/security/tpm0/binary_bios_measurements
    if [[ ! -e $EVENT_LOG ]]; then
        fail "Measured boot" "No TPM boot measurements found"
    else
        # GRUB measures into PCRs 8 and 9, systemd-boot and systemd-stub into 11 and 12
        if ! PCRS=$(tpm2_eventlog "$EVENT_LOG" 2>/dev/null); then
            TPM_ERR=$(tpm2_eventlog "$EVENT_LOG" 2>&1 >/dev/null)
            # The log's first event lists the PCR banks, and tpm2_eventlog can't replay an SM3_256 one
            read -ra HDR < <(od -An -v -tx1 -w4096 -N4096 "$EVENT_LOG" 2>/dev/null)
            SM3=0
            if [[ ${HDR[*]:32:16} == "53 70 65 63 20 49 44 20 45 76 65 6e 74 30 33 00" ]]; then
                for ((bank = 0; bank < 0x${HDR[56]:-0}; bank++)); do
                    [[ ${HDR[60 + 4 * bank]:-}${HDR[61 + 4 * bank]:-} == 1200 ]] && SM3=1
                done
            fi
            if (( SM3 )); then
                fail "Measured boot" "The SM3_256 PCR bank is enabled, so the boot log can't be read. Disable SM3_256 in your UEFI's TPM settings, then reboot."
            else
                fail "Measured boot" "Couldn't read the TPM boot log (tpm2_eventlog says: ${TPM_ERR//$'\n'/ })"
            fi
        elif grep -Eq '^\s*PCRIndex: (8|9|11|12)$' <<<"$PCRS"; then
            pass "Measured boot" "The boot manager recorded its measurements"
        else
            fail "Measured boot" "The firmware measured the boot, but the boot manager didn't"
        fi
    fi

    # 4. Signed kernel & kernel modules
    if [[ ! -r $KERNEL ]]; then
        fail "Signed kernel" "Couldn't find the running kernel at $KERNEL"
    # sbverify exits 0 for an unsigned kernel too, and nonzero only when it can't read the file
    elif ! SIGNERS=$(sbverify --list "$KERNEL" 2>&1); then
        fail "Signed kernel" "Couldn't read the kernel's signatures (sbverify says: ${SIGNERS//$'\n'/ })"
    else
        SIGNER_CN=$(sed -n 's|^ *- subject: .*/CN=\([^/]*\).*|\1|p' <<<"$SIGNERS" | head -n1)
        if ! grep -q 'subject:' <<<"$SIGNERS"; then
            fail "Signed kernel" "Kernel $(uname -r) is not signed"
        elif WELL_KNOWN_LINE=$(grep -Em1 "$WELL_KNOWN_KEYS" <<<"$SIGNERS"); then
            # A kernel can have several signatures, so name the well-known one
            SIGNER_CN=$(sed -n 's|.*/CN=\([^/]*\).*|\1|p' <<<"$WELL_KNOWN_LINE")
            pass "Signed kernel" "Kernel $(uname -r) is signed by '${SIGNER_CN:-unnamed}'"
        else
            fail "Signed kernel" "Kernel $(uname -r) is signed by '${SIGNER_CN:-unnamed}', which is not a well-known key"
        fi
    fi

    UNSIGNED=()
    MODULES=0
    while read -r mod _; do
        MODULES=$((MODULES + 1))
        [[ $(cat "/sys/module/$mod/taint" 2>/dev/null) == *E* ]] && UNSIGNED+=("$mod")
    done </proc/modules
    # Bazzite's drivers are signed with a key that's only trusted once Secure Boot is set up, so that's the fix
    if (( ! SECURE_BOOT )); then
        skip "Signed kernel modules" "Bazzite's drivers are only trusted with Secure Boot on. See the guide above."
    elif (( ${#UNSIGNED[@]} )); then
        fail "Signed kernel modules" "Unsigned modules loaded: ${UNSIGNED[*]}"
    elif (( $(cat /proc/sys/kernel/tainted) & 8192 )); then
        fail "Signed kernel modules" "An unsigned module was loaded during this boot (reboot to clear)"
    else
        pass "Signed kernel modules" "All ${MODULES} loaded modules are signed"
    fi

    # 5. IOMMU enabled, with passthrough disabled (not required on handhelds).
    # EAC wants both kargs on the command line, on AMD too, not just a kernel default
    PASSTHROUGH=()
    for arg in iommu=pt iommu=off iommu.passthrough=1 amd_iommu=pt amd_iommu=off intel_iommu=off; do
        has_karg "$arg" && PASSTHROUGH+=("$arg")
    done
    IOMMU_FIX=()
    for arg in "${PASSTHROUGH[@]}"; do
        IOMMU_FIX+=("--delete=${arg}")
    done
    for arg in iommu.passthrough=0 intel_iommu=on; do
        has_karg "$arg" || IOMMU_FIX+=("--append-if-missing=${arg}")
    done
    IOMMU_RUN="run 'rpm-ostree kargs ${IOMMU_FIX[*]}'"
    DEFAULT_PASSTHROUGH=0
    if ! has_karg iommu.passthrough=0 &&
        grep -q '^CONFIG_IOMMU_DEFAULT_PASSTHROUGH=y' "/usr/lib/modules/$(uname -r)/config" 2>/dev/null; then
        DEFAULT_PASSTHROUGH=1
    fi
    if ! compgen -G '/sys/class/iommu/*' >/dev/null; then
        if (( HANDHELD )); then
            pass "IOMMU enabled, passthrough disabled" "Not required on handheld devices"
        elif grep -q GenuineIntel /proc/cpuinfo; then
            fail "IOMMU enabled, passthrough disabled" "Enable VT-d in your BIOS${IOMMU_FIX[*]:+, then ${IOMMU_RUN}}"
        else
            fail "IOMMU enabled, passthrough disabled" "Enable IOMMU (AMD-Vi) in your BIOS${IOMMU_FIX[*]:+, then ${IOMMU_RUN}}"
        fi
    elif (( ! ${#IOMMU_FIX[@]} )); then
        pass "IOMMU enabled, passthrough disabled"
    elif (( HANDHELD )); then
        # The IOMMU kargs aren't needed on handhelds, so only mention it when passthrough is on
        if (( ${#PASSTHROUGH[@]} || DEFAULT_PASSTHROUGH )); then
            pass "IOMMU enabled, passthrough disabled" "Not required on handheld devices"
        else
            pass "IOMMU enabled, passthrough disabled"
        fi
    elif (( ${#PASSTHROUGH[@]} )); then
        fail "IOMMU enabled, passthrough disabled" "Passthrough is on (${PASSTHROUGH[*]}). To turn it off, ${IOMMU_RUN}"
    elif (( DEFAULT_PASSTHROUGH )); then
        fail "IOMMU enabled, passthrough disabled" "Passthrough is on by default in this kernel. To turn it off, ${IOMMU_RUN}"
    else
        fail "IOMMU enabled, passthrough disabled" "EAC needs iommu.passthrough=0 and intel_iommu=on on the kernel command line. To add them, ${IOMMU_RUN}"
    fi

    # 6. Kernel lockdown in exactly integrity mode, requested on the command line
    LOCKDOWN=$(sed -n 's/.*\[\(.*\)\].*/\1/p' /sys/kernel/security/lockdown 2>/dev/null)
    LOCKDOWN_FIX="--append-if-missing=lockdown=integrity"
    has_karg lockdown=confidentiality && LOCKDOWN_FIX="--delete=lockdown=confidentiality ${LOCKDOWN_FIX}"
    LOCKDOWN_RUN=" Run 'rpm-ostree kargs ${LOCKDOWN_FIX}'"
    # With Secure Boot off the kernel ignores enrolled MOKs, and lockdown refuses modules it can't verify,
    # so Bazzite's drivers (NVIDIA's included) would stop loading
    (( SECURE_BOOT )) || LOCKDOWN_RUN=" Set up Secure Boot first, then run this again. With Secure Boot off, lockdown stops Bazzite's drivers, like NVIDIA's, from loading."
    # Handhelds adjust TDP on the fly, so never hand them a lockdown command
    (( HANDHELD )) && LOCKDOWN_RUN=""
    if [[ $LOCKDOWN == integrity ]] && has_karg lockdown=integrity; then
        pass "Kernel lockdown integrity mode" "Lockdown mode is 'integrity'"
    elif [[ $LOCKDOWN == integrity ]]; then
        fail "Kernel lockdown integrity mode" "Lockdown mode is 'integrity', but EAC needs it set on the kernel command line.${LOCKDOWN_RUN}"
    elif [[ $LOCKDOWN == confidentiality ]]; then
        fail "Kernel lockdown integrity mode" "Lockdown mode is 'confidentiality', but EAC needs exactly 'integrity'.${LOCKDOWN_RUN}"
    elif (( HANDHELD )); then
        fail "Kernel lockdown integrity mode" "Lockdown mode is '${LOCKDOWN:-unavailable}'."
        printf '       %s\n' "${bold}Note:${normal} Handheld users should hold off on enabling kernel lockdown for now. We're working on a solution."
    else
        fail "Kernel lockdown integrity mode" "Lockdown mode is '${LOCKDOWN:-unavailable}'.${LOCKDOWN_RUN}"
    fi

    # 7. Kexec disabled, requested on the command line. EAC fails if the kernel has no kexec sysctl
    KEXEC_FIX="Run 'rpm-ostree kargs --append-if-missing=sysctl.kernel.kexec_load_disabled=1'"
    KEXEC=$(cat /proc/sys/kernel/kexec_load_disabled 2>/dev/null)
    if [[ -z $KEXEC ]]; then
        fail "Kexec disabled" "This kernel has no kexec_load_disabled sysctl, which EAC needs to read"
    elif [[ $KEXEC == 1 ]] && has_karg sysctl.kernel.kexec_load_disabled=1; then
        pass "Kexec disabled"
    elif [[ $KEXEC == 1 ]]; then
        fail "Kexec disabled" "Kexec is disabled, but EAC needs it disabled on the kernel command line. ${KEXEC_FIX}"
    else
        fail "Kexec disabled" "$KEXEC_FIX"
    fi

    # 8. BPF LSM active
    LSMS=$(cat /sys/kernel/security/lsm 2>/dev/null)
    if [[ ,$LSMS, == *,bpf,* ]]; then
        pass "BPF LSM active"
    elif [[ -z $LSMS ]]; then
        fail "BPF LSM active" "Couldn't read the active LSMs from /sys/kernel/security/lsm"
    else
        fail "BPF LSM active" "Active LSMs: ${LSMS}. Run 'rpm-ostree kargs --append-if-missing=lsm=${LSMS},bpf'"
    fi

    echo
    if (( FAILED )); then
        echo "${red}${bold}${FAILED} of $((PASSED + FAILED + SKIPPED)) checks failed.${normal} Fix the items above, then reboot and run this again."
        echo "Kernel argument changes take effect after a reboot."
        exit 0
    fi
    echo "${green}${bold}All $((PASSED + FAILED + SKIPPED)) checks passed.${normal} This system meets the EAC Linux v2 requirements."
