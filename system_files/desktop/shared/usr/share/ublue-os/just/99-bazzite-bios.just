# vim: set ft=make :

# Check BIOS settings that matter for gaming: Above 4G decoding, ReBAR (Resizable BAR), and more.
[group("gaming")]
check-bios:
    #!/usr/bin/bash
    set -uo pipefail
    source /usr/lib/ujust/ujust.sh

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

    # Largest assigned BAR of a PCI device. Sets LB_SIZE.
    # Returns 0 if a BAR was found, 1 if none are assigned, 2 if unreadable.
    LB_SIZE=0
    largest_bar() {
        local dev="$1" start end size
        LB_SIZE=0
        [[ -r "$dev/resource" ]] || return 2
        while read -r start end _flags; do
            (( start == 0 && end == 0 )) && continue
            size=$(( end - start + 1 ))
            if (( size > LB_SIZE )); then
                LB_SIZE=$size
            fi
        done < "$dev/resource"
        (( LB_SIZE > 0 ))
    }

    # Walk the PCIe extended config space for the Resizable BAR capability (ID 0x0015).
    # Returns 0 if found, 1 if not present, 2 if the config space can't be read.
    find_rebar_cap() {
        local cfg="$1/config" hex off cap b2 b3 next i
        [[ -r "$cfg" ]] || return 2
        hex=$(od -An -v -tx1 "$cfg" 2>/dev/null | tr -d ' \n') || return 2
        # Need the standard 256 bytes plus at least one extended header to say anything
        (( ${#hex} < 520 )) && return 2
        off=$(( 0x100 ))
        for (( i = 0; i < 64; i++ )); do
            (( off < 0x100 )) && return 1
            (( off * 2 + 8 > ${#hex} )) && return 2
            cap=$(( 16#${hex:$(( off * 2 + 2 )):2}${hex:$(( off * 2 )):2} ))
            b2=$(( 16#${hex:$(( off * 2 + 4 )):2} ))
            b3=$(( 16#${hex:$(( off * 2 + 6 )):2} ))
            if (( cap == 0x0015 )); then
                return 0
            fi
            next=$(( (b3 << 4) | (b2 >> 4) ))
            (( next == 0 )) && return 1
            # Next Capability Offset is absolute; guard against malformed chains
            (( next < 0x100 || (next % 4) != 0 )) && return 1
            off=$next
        done
        return 1
    }

    human_size() {
        local bytes=$1
        if (( bytes >= 1073741824 )); then
            printf '%dG' "$(( bytes / 1073741824 ))"
        elif (( bytes >= 1048576 )); then
            printf '%dM' "$(( bytes / 1048576 ))"
        elif (( bytes >= 1024 )); then
            printf '%dK' "$(( bytes / 1024 ))"
        else
            printf '%dB' "$bytes"
        fi
    }

    echo "${bold}BIOS settings check for gaming${normal}"
    echo

    # Collect GPUs (VGA and 3D controllers)
    GPU_DIRS=()
    for d in /sys/bus/pci/devices/*; do
        class=$(cat "$d/class" 2>/dev/null)
        [[ "$class" == 0x0300* || "$class" == 0x0302* ]] && GPU_DIRS+=("$d")
    done

    # 1. ReBAR (Resizable BAR): a GPU with ReBAR on exposes a BAR as large as its VRAM
    if (( ${#GPU_DIRS[@]} == 0 )); then
        skip "ReBAR (Resizable BAR)" "No VGA or 3D controller found"
    else
        REBAR_ENABLED=0
        REBAR_FIXABLE=0
        REBAR_DETAILS=()
        for d in "${GPU_DIRS[@]}"; do
            addr=${d##*/}
            largest_bar "$d"
            case $? in
                2)
                    REBAR_DETAILS+=("$addr: unknown (resource file unreadable)")
                    continue
                    ;;
                1)
                    REBAR_DETAILS+=("$addr: unknown (no BARs assigned)")
                    continue
                    ;;
            esac
            if (( LB_SIZE >= 1073741824 )); then
                REBAR_ENABLED=1
                REBAR_DETAILS+=("$addr: enabled, VRAM BAR is $(human_size "$LB_SIZE")")
            else
                find_rebar_cap "$d"
                case $? in
                    0)
                        REBAR_FIXABLE=1
                        REBAR_DETAILS+=("$addr: supported but not enabled")
                        ;;
                    1)
                        REBAR_DETAILS+=("$addr: not supported")
                        ;;
                    2)
                        REBAR_DETAILS+=("$addr: unknown (config space unreadable)")
                        ;;
                esac
            fi
        done
        DETAIL=$(printf '%s; ' "${REBAR_DETAILS[@]}")
        DETAIL=${DETAIL%; }
        if (( REBAR_ENABLED )); then
            pass "ReBAR (Resizable BAR)" "$DETAIL"
        elif (( REBAR_FIXABLE )); then
            fail "ReBAR (Resizable BAR)" "Your GPU supports ReBAR but it isn't enabled. Enable 'Above 4G Decoding' and 'Re-Size BAR Support' (AMD: 'Smart Access Memory') in your BIOS. $DETAIL"
        else
            skip "ReBAR (Resizable BAR)" "ReBAR is not enabled. $DETAIL"
        fi
    fi

    # 2. Above 4G decoding: required for ReBAR, observable as any BAR assigned above 4G
    ABOVE4G_DEV=""
    for d in /sys/bus/pci/devices/*; do
        [[ -r "$d/resource" ]] || continue
        while read -r start end _flags; do
            if (( start >= 0x100000000 )); then
                ABOVE4G_DEV=${d##*/}
                break 2
            fi
        done < "$d/resource"
    done
    if [[ -n "$ABOVE4G_DEV" ]]; then
        pass "Above 4G decoding" "64-bit BARs are assigned above the 4G boundary (e.g. $ABOVE4G_DEV)"
    else
        fail "Above 4G decoding" "No BARs are assigned above the 4G boundary. Enable 'Above 4G Decoding' in your BIOS; it's required for ReBAR."
    fi

    # 3. UEFI boot mode (CSM off)
    if [[ -d /sys/firmware/efi ]]; then
        pass "UEFI boot mode" "The system is booted in UEFI mode"
    else
        fail "UEFI boot mode" "The system is booted in legacy BIOS/CSM mode. Disable CSM in your BIOS for UEFI boot and Secure Boot."
    fi

    # 4. Secure Boot: needed by some anti-cheat, e.g. Easy Anti-Cheat v2
    if command -v mokutil >/dev/null 2>&1; then
        SB_STATE=$(mokutil --sb-state 2>&1)
        if [[ $SB_STATE == *"SecureBoot enabled"* && $SB_STATE != *"validation is disabled"* ]]; then
            pass "Secure Boot"
        elif [[ $SB_STATE == *"SecureBoot disabled"* ]]; then
            fail "Secure Boot" "Secure Boot is off. Some anti-cheat needs it, run 'ujust check-anticheat' for the full setup."
        else
            skip "Secure Boot" "Could not determine the Secure Boot state"
        fi
    else
        skip "Secure Boot" "mokutil is not installed"
    fi

    # 5. IOMMU (AMD-Vi / Intel VT-d): optional, needed for VMs, VFIO passthrough, some anti-cheat
    if compgen -G '/sys/class/iommu/*' >/dev/null; then
        pass "IOMMU (AMD-Vi / Intel VT-d)" "The IOMMU is enabled"
    else
        skip "IOMMU (AMD-Vi / Intel VT-d)" "The IOMMU is off. This is fine for most gaming, but enable AMD-Vi / Intel VT-d in your BIOS if you use VMs, VFIO passthrough, or play anti-cheat games that require it."
    fi

    # 6. SMT (Hyper-Threading): informational, some games run better with it off
    SMT_ACTIVE=$(cat /sys/devices/system/cpu/smt/active 2>/dev/null)
    if [[ -z "$SMT_ACTIVE" ]]; then
        skip "SMT (Hyper-Threading)" "Could not read the SMT state"
    elif (( SMT_ACTIVE == 1 )); then
        pass "SMT (Hyper-Threading)" "SMT is enabled"
    else
        skip "SMT (Hyper-Threading)" "SMT is disabled. This is a valid choice, some games run better with it off, but most benefit from it being on."
    fi

    echo
    TOTAL=$((PASSED + FAILED + SKIPPED))
    if (( FAILED > 0 )); then
        echo "${red}${bold}${FAILED} of ${TOTAL} checks failed.${normal} Fix the items above, then reboot and run this again."
    else
        echo "${green}${bold}All ${TOTAL} checks passed.${normal}"
    fi
