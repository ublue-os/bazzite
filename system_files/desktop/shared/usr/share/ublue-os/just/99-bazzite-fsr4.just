# vim: set ft=make :
# Global FSR 4 provider management. All implementation lives in this file.

[private]
alias toggle-global-fsr4 := global-fsr4

[private]
alias toggle-global-fsr4-rdna3 := global-fsr4-rdna3

# Set up global FSR 4 upscaling for compatible Proton games.
[group("gaming")]
global-fsr4 ACTION="" VALUE="":
    #!/usr/bin/bash
    set -- {{ quote(ACTION) }} {{ quote(VALUE) }}
    # Manage a user-supplied AMD FSR provider and global Proton upscaling options.
    set -euo pipefail

    # --- Config values ---

    DRIVER_VERSION='26.10.1'
    FSR_VERSION='4.1.2'
    DRIVER_URL='https://www.amd.com/en/resources/support-articles/release-notes/rn-rad-win-26-10-1.html'
    DLL_NAME='amdxcffx64.dll'
    DLL_MD5='d044b9133f11a5e4c6d286455215c419'

    DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
    [[ "$DATA_HOME" == /* ]] || DATA_HOME="$HOME/.local/share"

    FSR_DIR="$DATA_HOME/amd/fsr/$FSR_VERSION"
    DLL="$FSR_DIR/$DLL_NAME"

    # Retain the locations used by the existing Bazzite recipes.
    ENV_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/environment.d"
    ENV_FILE="$ENV_DIR/99-proton-fsr4.conf"
    LEGACY_FILES=("$ENV_DIR/99-proton-fsr4-rdna3.conf" "$ENV_DIR/proton-fsr4.conf")

    DOWNLOAD_DIR="$HOME/Downloads"
    if command -v xdg-user-dir >/dev/null; then
        DOWNLOAD_DIR="$(xdg-user-dir DOWNLOAD)" || DOWNLOAD_DIR="$HOME/Downloads"
    fi
    [[ -n "$DOWNLOAD_DIR" && "$DOWNLOAD_DIR" == /* ]] || DOWNLOAD_DIR="$HOME/Downloads"


    # --- Small helpers ---

    error() {
        printf 'Error: %s\n' "$*" >&2
    }

    verified() {
        [[ -f "$DLL" ]] &&
            [[ "$(md5sum -- "$DLL" | cut -d ' ' -f 1)" == "$DLL_MD5" ]]
    }

    confirm() {
        local answer

        if command -v ugum >/dev/null; then
            ugum confirm "$1"
        else
            read -r -p "$1 [y/N] " answer || return 1
            [[ "${answer,,}" == y || "${answer,,}" == yes ]]
        fi
    }

    choose() {
        local selected

        if command -v ugum >/dev/null; then
            ugum choose "$@"
        else
            PS3='Enter the number of your choice: '
            select selected in "$@"; do
                [[ -n "$selected" ]] && {
                    printf '%s\n' "$selected"
                    return 0
                }
            done
            return 1
        fi
    }

    restart_notice() {
        printf '%s\n' 'To apply your new global settings, log out and back in or restart your device.' \
            'Make sure your game launchers, including Steam, are fully closed and reopened before testing a game.'
    }

    # --- Reading and writing the environment.d settings files ---

    # Read values without sourcing arbitrary configuration as shell code.
    read_setting() {
        local key="$1" file="$2" value

        [[ -f "$file" ]] || return 0

        value=$(awk -v key="$key" '$0 ~ "^[[:space:]]*" key "[[:space:]]*=" {sub(/^[^=]*=[[:space:]]*/, ""); v=$0} END {print v}' "$file")
        if [[ "$value" == \"*\" ]]; then value="${value:1:${#value}-2}"; fi
        printf '%s' "$value"
    }

    get_upgrade() {
        local value file

        # Preserve the old RDNA3 flag rather than silently converting it to 1.
        for file in "$ENV_FILE" "${LEGACY_FILES[@]}"; do
            value=$(read_setting PROTON_FSR4_UPGRADE "$file")
            if [[ -n "$value" ]]; then
                printf '%s' "$value"
                return
            fi
        done

        for file in "$ENV_FILE" "${LEGACY_FILES[@]}"; do
            if [[ $(read_setting PROTON_FSR4_RDNA3_UPGRADE "$file") == 1 ]]; then
                printf 'legacy-rdna3'
                return
            fi
        done
    }

    get_model() {
        local model file

        for file in "$ENV_FILE" "${LEGACY_FILES[@]}"; do
            model=$(read_setting PROTON_FSR4_MODEL "$file")
            [[ -n "$model" ]] || model=$(read_setting FSR4_MODEL "$file")
            if [[ -n "$model" ]]; then
                model="${model,,}"
                if valid_model "$model"; then
                    printf '%s' "$model"
                    return
                fi
            fi
        done

        printf 'auto'
    }

    valid_model() {
        case "$1" in
            auto | fp8 | int8 | int8_lite | int8_rdna2) return 0 ;;
            *) return 1 ;;
        esac
    }

    # Only edit the FSR settings managed by these recipes. Preserve unrelated lines.
    # Use atomic replacement and never source these files as shell scripts.
    rewrite_file() {
        local file="$1" upgrade="$2" model="$3" temp

        mkdir -p -- "$ENV_DIR"
        temp=$(mktemp "$ENV_DIR/.fsr4.XXXXXXXX")

        if [[ -f "$file" ]]; then
            if ! awk '!/^[[:space:]]*(PROTON_FSR4_UPGRADE|PROTON_FSR4_RDNA3_UPGRADE|PROTON_FSR4_MODEL|FSR4_MODEL)[[:space:]]*=/' "$file" > "$temp"; then
                rm -f -- "$temp"
                return 1
            fi
        fi

        if [[ "$upgrade" == legacy-rdna3 ]]; then
            printf 'PROTON_FSR4_RDNA3_UPGRADE=1\n' >> "$temp"
        elif [[ -n "$upgrade" ]]; then
            printf 'PROTON_FSR4_UPGRADE="%s"\n' "$upgrade" >> "$temp"
        fi

        if [[ "$model" != auto ]]; then
            printf 'PROTON_FSR4_MODEL=%s\n' "$model" >> "$temp"
        fi

        if [[ -s "$temp" ]]; then
            mv -fT -- "$temp" "$file"
        else
            rm -f -- "$temp" "$file"
        fi
    }

    write_settings() {
        local upgrade="$1" model="$2" legacy

        valid_model "$model" || {
            error "Unknown model: $model. Choose auto, fp8, int8, int8_lite or int8_rdna2."
            return 1
        }

        # environment.d expands dollar expressions; reject uncommon paths requiring
        # escaping rather than writing a different path than the one verified.
        if [[ "$upgrade" == *'$'* ||
              "$upgrade" == *'"'* ||
              "$upgrade" == *'\'* ||
              "$upgrade" == *$'\n'* ||
              "$upgrade" == *$'\r'* ]]; then
            error 'The provider path contains characters that cannot be used in the global configuration. Your settings have not been changed.'
            return 1
        fi

        rewrite_file "$ENV_FILE" "$upgrade" "$model" || return 1

        for legacy in "${LEGACY_FILES[@]}"; do
            if [[ -f "$legacy" ]]; then
                rewrite_file "$legacy" '' auto || return 1
            fi
        done
    }

    # --- Provider installation ---

    extract_provider() (
        set -euo pipefail
        local archive="${1:-}" tool candidate temp found='' selection
        local -a archives=()

        if verified; then
            printf 'FSR %s is already installed and verified. You do not need to download the driver again.\nProvider location: %s\nYour Downloads folder: %s\n' "$FSR_VERSION" "$DLL" "$DOWNLOAD_DIR"
            return 0
        fi

        for tool in 7zz 7z 7za; do
            if command -v "$tool" >/dev/null; then break; fi
        done
        command -v "$tool" >/dev/null || {
            error 'A 7-Zip compatible extraction tool (7zz, 7z or 7za) is required but was not found. No provider was installed.'
            return 1
        }

        printf '\nTo install this version of FSR 4, you will need the full AMD Software: Adrenalin Edition %s Windows driver package.\n1. Open the following AMD download page in your browser:\n   %s\n' "$DRIVER_VERSION" "$DRIVER_URL"
        printf '2. Download the full Windows driver installer (.exe) and save it to:\n   %s\n3. Wait until the download finishes, then return here to continue.\nYou do not need to install the Windows driver or run the .exe. Bazzite will extract only the required FSR provider.\n\n' "$DOWNLOAD_DIR"

        if [[ -z "$archive" ]]; then
            while :; do
                archives=()
                if [[ -d "$DOWNLOAD_DIR" ]]; then
                    mapfile -d '' -t archives < <(find "$DOWNLOAD_DIR" -maxdepth 1 -type f -iname "*${DRIVER_VERSION}*.exe" -print0)
                fi

                if (( ${#archives[@]} == 1 )); then
                    archive="${archives[0]}"
                    break
                elif (( ${#archives[@]} > 1 )); then
                    selection=$(choose "${archives[@]}" 'Cancel') || return 1
                    [[ "$selection" != Cancel ]] || return 1
                    archive="$selection"
                    break
                fi

                printf 'The required driver installer was not found in your Downloads folder. If you are still downloading it, wait for the download to finish before continuing.\n'
                confirm 'Ready to check Downloads again? Choose No to cancel.' || return 1
            done
        fi

        [[ -f "$archive" ]] || {
            error "Could not find the driver installer at: $archive. Check the file location and try again."
            return 1
        }
        archive=$(realpath -- "$archive") || return 1

        mkdir -p -- "$FSR_DIR" || return 1
        temp=$(mktemp -d "$FSR_DIR/.extract.XXXXXXXX") || return 1
        trap 'rm -rf -- "$temp"' EXIT

        printf 'Extracting the FSR provider from:\n%s\nThis does not install the Windows driver.\n' "$archive"

        # Search the archive recursively, preserve member paths (there may be more
        # than one matching DLL), and accept only the known tested provider hash.
        if ! "$tool" x -y -o"$temp" '-ir!amdxcffx64.dll' "$archive" >/dev/null; then
            error 'Could not extract the FSR provider. Make sure the download is complete and that you downloaded the full AMD Windows driver installer from the link above.'
            return 1
        fi

        while IFS= read -r -d '' candidate; do
            if [[ "$(md5sum -- "$candidate" | cut -d ' ' -f 1)" == "$DLL_MD5" ]]; then
                found="$candidate"
                break
            fi
        done < <(find "$temp" -type f -iname "$DLL_NAME" -print0)

        [[ -n "$found" ]] || {
            error 'The expected FSR provider could not be verified. Check that you downloaded the specified AMD driver version and try again. Any previously installed provider has been left unchanged.'
            return 1
        }

        install -m 0644 -- "$found" "$temp/verified.dll" || return 1
        mv -fT -- "$temp/verified.dll" "$DLL" || return 1

        printf 'FSR %s provider installed and verified successfully.\nProvider location: %s\n' "$FSR_VERSION" "$DLL"
        printf 'The downloaded driver installer is no longer needed for this setup. You can keep it or delete it from:\n%s\n' "$archive"
    )

    # --- Model selection and provider configuration ---

    pick_model() {
        local choice

        printf '%s\n' '' 'Choose an FSR 4 upscaling model for your hardware.' 'These are starting recommendations, not restrictions. You can change the model later.' 'Your Proton version must support the selected model.' >&2

        choice=$(choose 'Automatic - let Proton choose (no global model override)' \
            'FP8 - recommended for RDNA 4 graphics (Radeon RX 9000 series)' \
            'INT8 - Recommended for RDNA 3 GPUs (Radeon RX 7000 series) and high-performance Ryzen AI Max APUs' \
            'INT8 Lite - recommended for handhelds and lower-power APUs (Steam Deck, Z1 Extreme, Z2 Extreme)' \
            'INT8 RDNA2 - recommended for RDNA 2 discrete GPUs (Radeon RX 6000 series)' 'Cancel') || return 1

        case "$choice" in
            Automatic*) printf 'auto' ;;
            FP8*) printf 'fp8' ;;
            INT8\ Lite*) printf 'int8_lite' ;;
            INT8\ RDNA2*) printf 'int8_rdna2' ;;
            INT8*) printf 'int8' ;;
            *) return 1 ;;
        esac
    }

    set_model() {
        valid_model "$1" || {
            error "Unknown model: $1. Choose auto, fp8, int8, int8_lite or int8_rdna2."
            return 1
        }

        write_settings "$(get_upgrade)" "$1"
        printf 'Your global FSR 4 model preference is now: %s\n' "$1"
        restart_notice
    }

    enable_provider() {
        verified || {
            error 'An installed, verified FSR provider was not found. Choose Install FSR 4.1.2 Provider in the Portal, or run ujust global-fsr4 --extract to get started.'
            return 1
        }

        write_settings "$DLL" "$(get_model)"
        printf 'Your installed FSR provider is now configured for compatible Proton games.\nProvider location: %s\n' "$DLL"
        restart_notice
    }

    enable_manifest() {
        write_settings 1 "$(get_model)"
        printf '%s\n' 'Global FSR 4 is now configured to use the provider supplied by your selected Proton version. Provider availability depends on that version.'
        restart_notice
    }

    enable_legacy_rdna3() {
        write_settings legacy-rdna3 "$(get_model)"
        printf '%s\n' 'The original RDNA 3 FSR upgrade option is now enabled (PROTON_FSR4_RDNA3_UPGRADE=1).'
        restart_notice
    }

    disable() {
        write_settings '' auto
        printf '%s\n' 'Global FSR 4 provider and model overrides have been removed. You can still configure FSR separately for individual games.'
        printf 'If you installed a local provider, it has been kept for future use. To remove it manually, delete this file:\n%s\n' "$DLL"
        restart_notice
    }

    # --- Flatpak launcher permissions ---

    flatpak_permissions() {
        local app
        local -a installed=() apps=(com.heroicgameslauncher.hgl io.github.Faugus.faugus-launcher com.usebottles.bottles)

        command -v flatpak >/dev/null || {
            printf 'Flatpak is not installed. No launcher permissions need to be changed.\n'
            return 0
        }

        for app in "${apps[@]}"; do
            if flatpak info "$app" >/dev/null 2>&1; then
                installed+=("$app")
            fi
        done

        (( ${#installed[@]} )) || {
            printf 'No supported Flatpak game launchers (Heroic, Faugus or Bottles) were found. No permissions have been changed.\n'
            return 0
        }

        printf 'Flatpak game launchers may not be able to read the installed FSR provider without permission. The following supported launchers were found:\n'
        printf '  %s\n' "${installed[@]}"
        printf 'Provider directory: %s\n' "$FSR_DIR"

        if confirm 'Allow these launchers read-only access to the FSR provider directory?'; then
            local failed=0
            for app in "${installed[@]}"; do
                if flatpak override --user --filesystem="$FSR_DIR:ro" "$app"; then
                    printf 'Read-only access configured for: %s\n' "$app"
                else
                    error "Could not grant provider access to $app. You can try again or configure access manually."
                    failed=1
                fi
            done

            printf '%s\n' 'Fully close and reopen these launchers to apply the new permissions.' \
                'If a launcher does not pick up your global FSR settings, you can also set the same environment variables in its per-game settings.'
            return "$failed"
        fi

        printf 'No Flatpak permissions changed. You can configure access later from the FSR 4 menu.\n'
    }

    # --- Status reporting ---

    status() {
        local upgrade model enabled=false installed=false checked=false mode=disabled

        upgrade=$(get_upgrade)
        model=$(get_model)

        [[ ! -f "$DLL" ]] || installed=true
        if verified; then checked=true; fi

        case "$upgrade" in
            '' | 0) ;;
            1)
                enabled=true
                mode=manifest
                ;;
            legacy-rdna3)
                enabled=true
                mode=legacy-rdna3
                ;;
            /*)
                enabled=true
                mode=local
                ;;
            *)
                enabled=true
                mode=version
                ;;
        esac

        if [[ "${1:-}" == --json || "${1:-}" == json ]]; then
            jq -n --arg provider_version "$FSR_VERSION" --arg driver_version "$DRIVER_VERSION" \
                --arg provider_path "$DLL" --arg upgrade "$upgrade" --arg mode "$mode" --arg model "$model" \
                --argjson provider_installed "$installed" --argjson provider_verified "$checked" --argjson global_enabled "$enabled" \
                '{provider_version:$provider_version,driver_version:$driver_version,provider_path:$provider_path,provider_installed:$provider_installed,provider_verified:$provider_verified,global_enabled:$global_enabled,provider_mode:$mode,upgrade_value:$upgrade,model:$model}'
        elif [[ "${1:-}" == portal ]]; then
            case "$mode" in
                local) printf 'enable\n' ;;
                disabled) printf 'disable\n' ;;
                *) printf 'enable-manifest\n' ;;
            esac
        elif [[ "$enabled" == true ]]; then
            printf 'enable\n'
        else
            printf 'disable\n'
        fi
    }

    # --- Guided setup ---

    guided_setup() {
        local action model

        printf '\nGlobal FSR 4 setup (current provider override: %s)\n' "$(status)"
        printf '%s\n' 'Configure FSR 4 upscaling for compatible Proton games. Your games and Proton version must support the feature.' 'Install the local provider to use FSR 4.1.2, or let your Proton version manage the provider.' 'These settings do not enable frame generation. Configure that separately for each game.' ''

        action=$(choose 'Install and enable FSR 4.1.2 (AMD driver download)' 'Let Proton manage FSR 4 on a per game basis' 'Choose or change your upscaling model' 'Allow Flatpak game launchers like Heroic or Faugus to use the override' 'Remove global FSR 4 overrides' 'Cancel') || return 0

        case "$action" in
            'Install and enable FSR 4.1.2 (AMD driver download)')
                extract_provider || return 1

                model=$(pick_model) || {
                    printf 'Model selection cancelled. The installed provider has been kept, and your global settings have not changed.\n'
                    return 0
                }

                write_settings "$DLL" "$model"
                printf 'Global FSR %s is configured. Selected model: %s\n' "$FSR_VERSION" "$model"
                restart_notice
                flatpak_permissions
                ;;

            'Let Proton manage FSR 4 on a per game basis')
                model=$(pick_model) || return 0
                write_settings 1 "$model"
                restart_notice
                ;;

            'Choose or change your upscaling model')
                model=$(pick_model) || return 0
                set_model "$model"
                ;;

            'Allow Flatpak game launchers like Heroic or Faugus to use the override')
                flatpak_permissions
                ;;

            'Remove global FSR 4 overrides')
                disable
                ;;

            *)
                printf 'No changes made.\n'
                ;;
        esac
    }

    # --- Command line interface ---

    usage() {
        cat <<'EOF'
    Usage: ujust global-fsr4 [action] [value]
      (no arguments)         Interactive configuration
      --extract [archive]    Extract and verify a user-downloaded AMD installer
      --enable               Enable verified local provider globally
      --enable-manifest      Use Proton's manifest-selected default provider
      --select-model         Interactive model selection
      --set-model MODEL      auto | fp8 | int8 | int8_lite | int8_rdna2
      --flatpak-permissions  Offer read-only provider access to installed launchers
      --disable              Remove global provider and model settings; retain DLL
      --status [--json]      Read configured state, without modifying it
      status portal          Return Portal option ID for current provider mode
      enable                 Legacy compatibility: enable manifest default
      disable                Legacy compatibility: remove global settings
    EOF
    }

    [[ "$EUID" != 0 ]] || {
        error 'Run this setup as your normal user without sudo. FSR settings apply to your own account.'
        exit 1
    }

    case "${1:-}" in
        '')
            guided_setup
            ;;

        --extract | extract)
            extract_provider "${2:-}"
            ;;

        --enable | enable-local)
            enable_provider
            ;;

        --enable-manifest | enable-manifest | enable)
            enable_manifest
            ;;

        --select-model | select-model)
            if model=$(pick_model); then
                set_model "$model"
            fi
            ;;

        --set-model | set-model)
            [[ -n "${2:-}" ]] || { usage >&2; exit 1; }
            set_model "$2"
            ;;

        --flatpak-permissions | flatpak-permissions)
            flatpak_permissions
            ;;

        --disable | disable)
            disable
            ;;

        --status | status)
            status "${2:-}"
            ;;

        legacy-rdna3)
            case "${2:-}" in
                enable | Enable) enable_legacy_rdna3 ;;
                disable | Disable) disable ;;
                status) status ;;
                '') guided_setup ;;
                *) usage >&2; exit 1 ;;
            esac
            ;;

        --help | help | -h)
            usage
            ;;

        *)
            error "Unknown action: $1. Use --help to see available commands."
            usage >&2
            exit 1
            ;;
    esac

# Preserve the former RDNA3 command without adding another chooser entry.
[private]
global-fsr4-rdna3 ACTION="": (global-fsr4 "legacy-rdna3" ACTION)
