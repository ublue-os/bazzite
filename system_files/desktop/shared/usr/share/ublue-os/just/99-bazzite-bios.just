# vim: set ft=make :

# Check BIOS and hardware settings that matter for gaming: Above 4G decoding, ReBAR, CPU scaling, clocksource, PCIe link width, and more. The memory speed and channel checks need root: run 'sudo ujust check-bios' to include them.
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

    # Best-effort memory channel identifier from a DMI locator string, e.g. "A"
    # from "ChannelA-DIMM0" or "0" from "CHANNEL 0". Intel 12th gen and newer
    # name channels per memory controller ("Controller0-ChannelA",
    # "Controller1-ChannelA" are two different channels), so the controller is
    # part of the key there ("C0-A"). Prints nothing when no channel can be
    # determined; locator naming is vendor-specific.
    channel_of() {
        local s="${1^^}" re ctrl=""
        re='CONTROLLER[-_ ]?([0-9]+)'
        [[ "$s" =~ $re ]] && ctrl="C${BASH_REMATCH[1]}-"
        re='CHANNEL[-_ ]?([A-Z0-9]+)'
        if [[ "$s" =~ $re ]]; then
            printf '%s%s' "$ctrl" "${BASH_REMATCH[1]}"
            return
        fi
        re='DIMM?[-_ ]?([AB])[0-9]*'
        if [[ "$s" =~ $re ]]; then
            printf '%s' "${BASH_REMATCH[1]}"
        fi
    }

    # Parse dmidecode type 17 (Memory Device) into parallel arrays describing
    # the populated DIMMs: MEM_SIZE, MEM_RATED and MEM_CONF (speed strings),
    # MEM_LOC (locator + bank locator text).
    MEM_SIZE=(); MEM_RATED=(); MEM_CONF=(); MEM_LOC=()
    parse_memory_dmi() {
        local line field val in_dev=0
        local cur_size="" cur_rated="" cur_conf="" cur_loc=""
        MEM_SIZE=(); MEM_RATED=(); MEM_CONF=(); MEM_LOC=()
        while IFS= read -r line; do
            if [[ "$line" == "Memory Device" ]]; then
                if (( in_dev )) && [[ -n "$cur_size" && "$cur_size" != "No Module Installed" ]]; then
                    MEM_SIZE+=("$cur_size"); MEM_RATED+=("$cur_rated")
                    MEM_CONF+=("$cur_conf"); MEM_LOC+=("$cur_loc")
                fi
                in_dev=1
                cur_size=""; cur_rated=""; cur_conf=""; cur_loc=""
                continue
            fi
            (( in_dev )) || continue
            [[ "$line" == $'\t'* ]] || continue
            field="${line%%:*}"
            val="${line#*:}"
            val="${val#"${val%%[![:space:]]*}"}"
            case "$field" in
                $'\tSize') cur_size="$val" ;;
                $'\tSpeed') cur_rated="$val" ;;
                $'\tConfigured Memory Speed'|$'\tConfigured Clock Speed') cur_conf="$val" ;;
                $'\tLocator'|$'\tBank Locator') cur_loc+=" $val" ;;
            esac
        done < <(dmidecode -t 17 2>/dev/null)
        if (( in_dev )) && [[ -n "$cur_size" && "$cur_size" != "No Module Installed" ]]; then
            MEM_SIZE+=("$cur_size"); MEM_RATED+=("$cur_rated")
            MEM_CONF+=("$cur_conf"); MEM_LOC+=("$cur_loc")
        fi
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
            # Largest resizable BAR of this GPU. (Not "n": ujust's libcolors.sh
            # declares n, b and u readonly, and a readonly loop variable aborts the loop.)
            RESIZE_MAX=0
            for bar in 0 1 2 3 4 5; do
                if [[ -e "$d/resource${bar}_resize" ]] && (( ${BAR_SIZES[$bar]:-0} > RESIZE_MAX )); then
                    RESIZE_MAX=${BAR_SIZES[$bar]:-0}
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

    # 7. CPU frequency scaling driver: amd-pstate/intel_pstate need the BIOS to
    # expose CPPC; acpi-cpufreq usually means it doesn't (CSM/legacy boot, CPPC
    # disabled, or a CPU too old for CPPC).
    SCALING_DRIVER=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_driver 2>/dev/null)
    case "$SCALING_DRIVER" in
        amd-pstate*)
            # amd-pstate mode: active boosts more aggressively than passive
            PSTATE_MODE=$(cat /sys/devices/system/cpu/amd_pstate/status 2>/dev/null)
            case "$PSTATE_MODE" in
                passive)
                    skip "CPU frequency scaling (CPPC)" "Using $SCALING_DRIVER in passive mode, which boosts less aggressively than active mode. Active mode is selected with the amd_pstate=active kernel argument and needs CPPC exposed by the BIOS."
                    ;;
                "")
                    pass "CPU frequency scaling (CPPC)" "Using $SCALING_DRIVER (mode unreadable)"
                    ;;
                *)
                    pass "CPU frequency scaling (CPPC)" "Using $SCALING_DRIVER ($PSTATE_MODE mode)"
                    ;;
            esac
            ;;
        intel_pstate|intel_cpufreq)
            pass "CPU frequency scaling (CPPC)" "Using $SCALING_DRIVER"
            ;;
        acpi-cpufreq)
            skip "CPU frequency scaling (CPPC)" "Using acpi-cpufreq. Modern Ryzen/Intel CPUs run faster with amd-pstate/intel_pstate, which need CPPC exposed by the BIOS (UEFI boot with CSM off, CPPC enabled). Older CPUs only support acpi-cpufreq."
            ;;
        "")
            skip "CPU frequency scaling (CPPC)" "Could not read the scaling driver"
            ;;
        *)
            skip "CPU frequency scaling (CPPC)" "Using $SCALING_DRIVER"
            ;;
    esac

    # 8. CPU boost (turbo): disabled boost costs a lot of single-thread
    # performance. Can be turned off in the BIOS, by a kernel argument, or by
    # the driver (intel_pstate no_turbo); not all drivers expose a boost file.
    BOOST=$(cat /sys/devices/system/cpu/cpufreq/boost 2>/dev/null)
    NO_TURBO=$(cat /sys/devices/system/cpu/intel_pstate/no_turbo 2>/dev/null)
    if [[ "$BOOST" == "1" || "$NO_TURBO" == "0" ]]; then
        pass "CPU boost (turbo)" "CPU boost is enabled"
    elif [[ "$BOOST" == "0" || "$NO_TURBO" == "1" ]]; then
        skip "CPU boost (turbo)" "CPU boost is disabled, which costs single-thread performance. Enable turbo/boost in your BIOS; it can also be disabled deliberately for thermals or battery life."
    else
        skip "CPU boost (turbo)" "Could not read the boost state (not exposed by this driver)"
    fi

    # 9. HPET as the active clocksource can cause stutter in some games; TSC is preferred
    CLKSOURCE=$(cat /sys/devices/system/clocksource/clocksource0/current_clocksource 2>/dev/null)
    case "$CLKSOURCE" in
        tsc)
            pass "HPET clocksource" "TSC is the active clocksource, HPET is not in use"
            ;;
        hpet)
            skip "HPET clocksource" "HPET is the active clocksource and can cause stutter in some games. Disable HPET in your BIOS if your CPU has a reliable TSC."
            ;;
        "")
            skip "HPET clocksource" "Could not read the active clocksource"
            ;;
        *)
            skip "HPET clocksource" "The active clocksource is $CLKSOURCE, not TSC"
            ;;
    esac

    # 10. GPU PCIe link width: running below the device's max width (e.g. x8 of
    # x16) reduces bandwidth. Link speed is deliberately not part of the
    # verdict: it downshifts at idle due to ASPM power management.
    if (( ${#GPU_DIRS[@]} == 0 )); then
        skip "GPU PCIe link width" "No VGA or 3D controller found"
    else
        LINK_OK=0
        LINK_BAD=()
        LINK_UNKNOWN=()
        for d in "${GPU_DIRS[@]}"; do
            addr=${d##*/}
            cur_w=$(cat "$d/current_link_width" 2>/dev/null)
            max_w=$(cat "$d/max_link_width" 2>/dev/null)
            if [[ "$cur_w" =~ ^[0-9]+$ && "$max_w" =~ ^[0-9]+$ ]]; then
                if (( cur_w < max_w )); then
                    LINK_BAD+=("$addr: x$cur_w of x$max_w")
                else
                    LINK_OK=$(( LINK_OK + 1 ))
                fi
            else
                LINK_UNKNOWN+=("$addr")
            fi
        done
        if (( ${#LINK_BAD[@]} > 0 )); then
            DETAIL=$(printf '%s; ' "${LINK_BAD[@]}")
            DETAIL=${DETAIL%; }
            fail "GPU PCIe link width" "$DETAIL. Bandwidth is reduced; check the physical slot or riser, and any slot bifurcation settings in your BIOS."
        elif (( LINK_OK > 0 )); then
            MSG="$LINK_OK of ${#GPU_DIRS[@]} GPUs at full link width"
            (( ${#LINK_UNKNOWN[@]} > 0 )) && MSG+=", unreadable for: ${LINK_UNKNOWN[*]}"
            pass "GPU PCIe link width" "$MSG"
        else
            skip "GPU PCIe link width" "Could not read link width for any GPU (${LINK_UNKNOWN[*]})"
        fi
    fi

    # 11. GPU DPM performance level (AMD): a tuning tool can leave the GPU
    # clock-capped with nothing wrong in the BIOS. Not exposed on NVIDIA/Intel.
    if (( ${#GPU_DIRS[@]} == 0 )); then
        skip "GPU DPM performance level" "No VGA or 3D controller found"
    else
        DPM_LOW=()
        DPM_OK=0
        DPM_OTHER=()
        DPM_UNKNOWN=()
        for d in "${GPU_DIRS[@]}"; do
            addr=${d##*/}
            DPM_FILE=""
            for f in "$d/power_dpm_force_performance_level" "$d"/drm/card*/device/power_dpm_force_performance_level; do
                if [[ -r "$f" ]]; then
                    DPM_FILE="$f"
                    break
                fi
            done
            if [[ -z "$DPM_FILE" ]]; then
                DPM_UNKNOWN+=("$addr")
                continue
            fi
            DPM_LEVEL=$(<"$DPM_FILE")
            case "$DPM_LEVEL" in
                auto|high)
                    DPM_OK=$(( DPM_OK + 1 ))
                    ;;
                low)
                    DPM_LOW+=("$addr: $DPM_FILE")
                    ;;
                *)
                    DPM_OTHER+=("$addr: $DPM_LEVEL")
                    ;;
            esac
        done
        if (( ${#DPM_LOW[@]} > 0 )); then
            DETAIL=$(printf '%s; ' "${DPM_LOW[@]}")
            DETAIL=${DETAIL%; }
            fail "GPU DPM performance level" "GPU clocks are capped by a forced 'low' performance level ($DETAIL). Reset each with: echo auto | sudo tee <file>"
        elif (( DPM_OK > 0 )); then
            MSG="$DPM_OK of ${#GPU_DIRS[@]} GPUs at automatic/high DPM level"
            (( ${#DPM_OTHER[@]} > 0 )) && MSG+="; other levels: ${DPM_OTHER[*]}"
            (( ${#DPM_UNKNOWN[@]} > 0 )) && MSG+=", not exposed for: ${DPM_UNKNOWN[*]}"
            pass "GPU DPM performance level" "$MSG"
        elif (( ${#DPM_OTHER[@]} > 0 )); then
            skip "GPU DPM performance level" "Non-standard DPM level: ${DPM_OTHER[*]} (manual overclocking?)"
        else
            skip "GPU DPM performance level" "Not exposed by the driver for any GPU (${DPM_UNKNOWN[*]}), which is normal on NVIDIA/Intel"
        fi
    fi

    # 12. NVMe PCIe link: a drive negotiated below its max width or generation
    # means slower load times. Speed can read low at idle due to ASPM, so a
    # speed-only mismatch skips with a caveat instead of failing.
    NVME_DIRS=()
    for d in /sys/bus/pci/devices/*; do
        class=$(cat "$d/class" 2>/dev/null)
        [[ "$class" == 0x0108* ]] && NVME_DIRS+=("$d")
    done
    if (( ${#NVME_DIRS[@]} == 0 )); then
        skip "NVMe PCIe link" "No NVMe controller found"
    else
        NVME_OK=0
        NVME_SLOW=()
        NVME_BAD=()
        NVME_UNKNOWN=()
        for d in "${NVME_DIRS[@]}"; do
            addr=${d##*/}
            cur_w=$(cat "$d/current_link_width" 2>/dev/null)
            max_w=$(cat "$d/max_link_width" 2>/dev/null)
            cur_s=$(cat "$d/current_link_speed" 2>/dev/null)
            max_s=$(cat "$d/max_link_speed" 2>/dev/null)
            if [[ ! "$cur_w" =~ ^[0-9]+$ || ! "$max_w" =~ ^[0-9]+$ ]]; then
                NVME_UNKNOWN+=("$addr")
                continue
            fi
            if (( cur_w < max_w )); then
                NVME_BAD+=("$addr: x$cur_w of x$max_w")
                continue
            fi
            # Link speed as integer GT/s (2.5/5/8/16/32 -> 2/5/8/16/32)
            cur_g=${cur_s%%.*}
            max_g=${max_s%%.*}
            if [[ "$cur_g" =~ ^[0-9]+$ && "$max_g" =~ ^[0-9]+$ ]] && (( cur_g < max_g )); then
                NVME_SLOW+=("$addr: ${cur_s%% *} GT/s of ${max_s%% *} GT/s")
            else
                NVME_OK=$(( NVME_OK + 1 ))
            fi
        done
        if (( ${#NVME_BAD[@]} > 0 )); then
            DETAIL=$(printf '%s; ' "${NVME_BAD[@]}")
            DETAIL=${DETAIL%; }
            fail "NVMe PCIe link" "$DETAIL. Check the slot and any bifurcation settings in your BIOS."
        elif (( ${#NVME_SLOW[@]} > 0 )); then
            DETAIL=$(printf '%s; ' "${NVME_SLOW[@]}")
            DETAIL=${DETAIL%; }
            skip "NVMe PCIe link" "Negotiated below max speed: $DETAIL. This can be idle power saving (ASPM); if it stays low under load, check the slot and BIOS PCIe settings."
        elif (( NVME_OK > 0 )); then
            MSG="$NVME_OK of ${#NVME_DIRS[@]} NVMe drives at full link width and speed"
            (( ${#NVME_UNKNOWN[@]} > 0 )) && MSG+=", unreadable for: ${NVME_UNKNOWN[*]}"
            pass "NVMe PCIe link" "$MSG"
        else
            skip "NVMe PCIe link" "Could not read link status for any NVMe drive (${NVME_UNKNOWN[*]})"
        fi
    fi

    # 13./14. Memory speed and channel layout. DMI data requires
    # root, so these only run when the whole recipe is run via sudo; otherwise
    # they skip with a hint.
    if (( EUID != 0 )); then
        skip "Memory speed" "Needs root to read DMI data; run 'sudo ujust check-bios' to include the memory checks"
        skip "Memory channels (dual-channel)" "Needs root to read DMI data; run 'sudo ujust check-bios' to include the memory checks"
    elif ! command -v dmidecode >/dev/null 2>&1; then
        skip "Memory speed" "dmidecode is not installed"
        skip "Memory channels (dual-channel)" "dmidecode is not installed"
    else
        parse_memory_dmi
        if (( ${#MEM_SIZE[@]} == 0 )); then
            skip "Memory speed" "No populated memory devices found in DMI data"
            skip "Memory channels (dual-channel)" "No populated memory devices found in DMI data"
        else
            # 13. Memory speed: configured vs reported speed per DIMM. On many
            # boards the DMI "Speed" field is the JEDEC speed from the SPD, not
            # the XMP/EXPO rating, so a kit running at JEDEC with its profile
            # off looks the same as one at full speed. This check can only
            # catch memory running below the reported speed (CPU or board
            # limits, four DIMMs, mixed kits), and the PASS text says so.
            BELOW=()
            RATED_OK=0
            SPEED_UNKNOWN=0
            for i in "${!MEM_SIZE[@]}"; do
                rated="${MEM_RATED[$i]%% *}"
                conf="${MEM_CONF[$i]%% *}"
                if [[ "$rated" =~ ^[0-9]+$ && "$conf" =~ ^[0-9]+$ ]]; then
                    if (( conf < rated )); then
                        BELOW+=("${MEM_SIZE[$i]} DIMM at ${conf} of ${rated} MT/s")
                    else
                        RATED_OK=$(( RATED_OK + 1 ))
                    fi
                else
                    SPEED_UNKNOWN=$(( SPEED_UNKNOWN + 1 ))
                fi
            done
            if (( ${#BELOW[@]} > 0 )); then
                DETAIL=$(printf '%s; ' "${BELOW[@]}")
                DETAIL=${DETAIL%; }
                fail "Memory speed" "Memory runs below the speed its modules report: $DETAIL. This usually comes from CPU or board limits (often with four DIMMs) or mixed kits; check the memory settings in your BIOS."
            elif (( RATED_OK > 0 )); then
                MSG="$RATED_OK of ${#MEM_SIZE[@]} populated DIMMs run at or above the speed they report"
                (( SPEED_UNKNOWN > 0 )) && MSG+=", $SPEED_UNKNOWN with unknown speed"
                MSG+=". DMI data can't show whether an XMP/EXPO profile is enabled: if your kit is rated faster, enable the profile in your BIOS."
                pass "Memory speed" "$MSG"
            else
                skip "Memory speed" "Could not read rated and configured speeds from DMI data"
            fi

            # 14. Memory channels: dual-channel needs populated DIMMs on at
            # least two channels. Locator naming is vendor-specific, so this is
            # a best-effort parse.
            declare -A CHAN_SEEN=()
            CHAN_EMPTY=0
            for i in "${!MEM_SIZE[@]}"; do
                k=$(channel_of "${MEM_LOC[$i]}")
                if [[ -z "$k" ]]; then
                    CHAN_EMPTY=$(( CHAN_EMPTY + 1 ))
                else
                    CHAN_SEEN["$k"]=1
                fi
            done
            NCHAN=${#CHAN_SEEN[@]}
            NDIMMS=${#MEM_SIZE[@]}
            if (( NDIMMS == 1 )); then
                skip "Memory channels (dual-channel)" "Only one memory module is populated, so memory runs in single-channel mode. If your board has free DIMM slots, install a matching second module in the other channel for full bandwidth."
            elif (( NCHAN >= 2 )); then
                KEYS=$(printf '%s\n' "${!CHAN_SEEN[@]}" | sort | tr '\n' ' ')
                pass "Memory channels (dual-channel)" "$NDIMMS modules populated across channels: ${KEYS% }"
            elif (( NCHAN == 1 && CHAN_EMPTY == 0 )); then
                skip "Memory channels (dual-channel)" "All $NDIMMS modules are on channel ${!CHAN_SEEN[@]}, so memory runs in single-channel mode. Move a module to the other channel for dual-channel bandwidth."
            else
                skip "Memory channels (dual-channel)" "Could not determine the channel layout from the DMI locators of the $NDIMMS populated modules."
            fi
        fi
    fi

    echo
    TOTAL=$((PASSED + FAILED + SKIPPED))
    if (( FAILED > 0 )); then
        echo "${red}${bold}${FAILED} of ${TOTAL} checks failed.${normal} Fix the items above, then reboot and run this again."
    elif (( SKIPPED > 0 )); then
        echo "${green}${bold}No failures:${normal} ${PASSED} passed, ${SKIPPED} skipped (${TOTAL} checks in total)."
    else
        echo "${green}${bold}All ${TOTAL} checks passed.${normal}"
    fi
