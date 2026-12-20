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

    # Sizes of a PCI device's six BARs, indexed by BAR number. Sets BAR_SIZES.
    # Returns 0 if read, 1 if no BARs are assigned, 2 if unreadable.
    BAR_SIZES=()
    read_bar_sizes() {
        local dev="$1" start end _flags i=0 s any=0
        BAR_SIZES=()
        [[ -r "$dev/resource" ]] || return 2
        while read -r start end _flags; do
            if (( i < 6 )); then
                if (( start == 0 && end == 0 )); then
                    BAR_SIZES+=(0)
                else
                    BAR_SIZES+=( $(( end - start + 1 )) )
                fi
            fi
            i=$(( i + 1 ))
        done < "$dev/resource"
        (( ${#BAR_SIZES[@]} > 0 )) || return 1
        for s in "${BAR_SIZES[@]}"; do
            (( s > 0 )) && any=1
        done
        (( any == 1 ))
    }

    # VRAM size of a GPU in bytes, when the driver exposes it to unprivileged
    # users. Sets VRAM_SIZE to 0 when unknown.
    VRAM_SIZE=0
    vram_size() {
        local dev="$1" addr bus total
        VRAM_SIZE=0
        addr=${dev##*/}
        if [[ -r "$dev/mem_info_vram_total" ]]; then
            # AMD (amdgpu): world-readable file in the PCI device directory, in bytes
            VRAM_SIZE=$(<"$dev/mem_info_vram_total")
        elif command -v nvidia-smi >/dev/null 2>&1; then
            # NVIDIA: nvidia-smi reports MiB and an 8-digit PCI domain
            while IFS=, read -r bus total; do
                bus=${bus//[[:space:]]/}
                total=${total//[[:space:]]/}
                if [[ "$bus" == "0000$addr" && "$total" =~ ^[0-9]+$ ]]; then
                    VRAM_SIZE=$(( total * 1048576 ))
                    break
                fi
            done < <(nvidia-smi --query-gpu=pci.bus_id,memory.total --format=csv,noheader,nounits 2>/dev/null)
        fi
        [[ "$VRAM_SIZE" =~ ^[0-9]+$ ]] || VRAM_SIZE=0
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

    # 1. ReBAR (Resizable BAR): enabled when a resizable BAR is large, either
    # >= 1 GiB or >= the GPU's VRAM when the driver reports it. The kernel only
    # creates resourceN_resize files for BARs with the Resizable BAR capability,
    # and their existence is visible to unprivileged users (reading the PCI config
    # space directly would not be: without CAP_SYS_ADMIN the kernel only returns
    # its first 64 bytes).
    REBAR_CAP_PRESENT=0
    if (( ${#GPU_DIRS[@]} == 0 )); then
        skip "ReBAR (Resizable BAR)" "No VGA or 3D controller found"
    else
        REBAR_ENABLED=0
        REBAR_FIXABLE=0
        REBAR_UNKNOWN=0
        REBAR_DETAILS=()
        for d in "${GPU_DIRS[@]}"; do
            addr=${d##*/}
            read_bar_sizes "$d"
            case $? in
                2)
                    REBAR_UNKNOWN=$(( REBAR_UNKNOWN + 1 ))
                    REBAR_DETAILS+=("$addr: unknown (resource file unreadable)")
                    continue
                    ;;
                1)
                    REBAR_UNKNOWN=$(( REBAR_UNKNOWN + 1 ))
                    REBAR_DETAILS+=("$addr: unknown (no BARs assigned)")
                    continue
                    ;;
            esac
            # Largest resizable BAR of this GPU
            RESIZE_MAX=0
            for n in 0 1 2 3 4 5; do
                if [[ -e "$d/resource${n}_resize" ]] && (( ${BAR_SIZES[$n]:-0} > RESIZE_MAX )); then
                    RESIZE_MAX=${BAR_SIZES[$n]:-0}
                fi
            done
            if (( RESIZE_MAX == 0 )); then
                REBAR_DETAILS+=("$addr: not supported")
                continue
            fi
            REBAR_CAP_PRESENT=1
            vram_size "$d"
            if (( RESIZE_MAX >= 1073741824 )) || (( VRAM_SIZE > 0 && RESIZE_MAX >= VRAM_SIZE )); then
                REBAR_ENABLED=1
                REBAR_DETAILS+=("$addr: enabled, resizable BAR is $(human_size "$RESIZE_MAX")")
            else
                REBAR_FIXABLE=1
                if (( VRAM_SIZE > 0 )); then
                    REBAR_DETAILS+=("$addr: supported but not enabled (resizable BAR $(human_size "$RESIZE_MAX") of $(human_size "$VRAM_SIZE") VRAM)")
                else
                    REBAR_DETAILS+=("$addr: supported but not enabled (resizable BAR $(human_size "$RESIZE_MAX"))")
                fi
            fi
        done
        DETAIL=$(printf '%s; ' "${REBAR_DETAILS[@]}")
        DETAIL=${DETAIL%; }
        if (( REBAR_ENABLED )); then
            pass "ReBAR (Resizable BAR)" "$DETAIL"
        elif (( REBAR_FIXABLE )); then
            fail "ReBAR (Resizable BAR)" "Your GPU supports ReBAR but it isn't enabled. Enable 'Above 4G Decoding' and 'Re-Size BAR Support' (AMD: 'Smart Access Memory') in your BIOS. $DETAIL"
        elif (( REBAR_UNKNOWN > 0 )); then
            skip "ReBAR (Resizable BAR)" "Could not be determined whether ReBAR is enabled. $DETAIL"
        else
            skip "ReBAR (Resizable BAR)" "ReBAR is not supported by this GPU. $DETAIL"
        fi
    fi

    # 2. Above 4G decoding: required for ReBAR, observable as any BAR assigned above 4G.
    # Only fail when a ReBAR-capable GPU would need it; on systems with nothing mapped high
    # (iGPU-only, or GPUs without ReBAR) BAR placement alone can't prove it's disabled.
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
    elif (( REBAR_CAP_PRESENT )); then
        fail "Above 4G decoding" "A GPU supports ReBAR, but no BARs are assigned above the 4G boundary. Enable 'Above 4G Decoding' in your BIOS; it's required for ReBAR."
    else
        skip "Above 4G decoding" "Nothing is mapped above the 4G boundary and no ReBAR-capable GPU was found, so this can't be determined from BAR placement."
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
    SMT_CONTROL=$(cat /sys/devices/system/cpu/smt/control 2>/dev/null)
    case "$SMT_CONTROL" in
        notsupported)
            skip "SMT (Hyper-Threading)" "This CPU doesn't support SMT"
            ;;
        on)
            pass "SMT (Hyper-Threading)" "SMT is enabled"
            ;;
        off|forceoff)
            skip "SMT (Hyper-Threading)" "SMT is disabled. This is a valid choice, some games run better with it off, but most benefit from it being on."
            ;;
        *)
            # smt/control unreadable; fall back to smt/active
            SMT_ACTIVE=$(cat /sys/devices/system/cpu/smt/active 2>/dev/null)
            if [[ -z "$SMT_ACTIVE" ]]; then
                skip "SMT (Hyper-Threading)" "Could not read the SMT state"
            elif (( SMT_ACTIVE == 1 )); then
                pass "SMT (Hyper-Threading)" "SMT is enabled"
            else
                skip "SMT (Hyper-Threading)" "SMT is disabled. This is a valid choice, some games run better with it off, but most benefit from it being on."
            fi
            ;;
    esac

    echo
    TOTAL=$((PASSED + FAILED + SKIPPED))
    if (( FAILED > 0 )); then
        echo "${red}${bold}${FAILED} of ${TOTAL} checks failed.${normal} Fix the items above, then reboot and run this again."
    elif (( SKIPPED > 0 )); then
        echo "${green}${bold}No failures:${normal} ${PASSED} passed, ${SKIPPED} skipped (${TOTAL} checks in total)."
    else
        echo "${green}${bold}All ${TOTAL} checks passed.${normal}"
    fi
