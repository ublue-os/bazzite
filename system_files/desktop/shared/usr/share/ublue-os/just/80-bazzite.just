# vim: set ft=make :

# Disable NTFS/exFAT monitor and notification service
_disable-ntfs-service:
    #!/usr/bin/bash
    systemctl disable --now --user ntfs-nag.service
    systemctl mask --now --user ntfs-nag.service

# Install System Flatpaks (Support for Rebasing)
_install-system-flatpaks:
    #!/usr/bin/bash
    IMAGE_INFO="/usr/share/ublue-os/image-info.json"
    BASE_IMAGE_NAME=$(jq -r '."base-image-name"' < $IMAGE_INFO)
    if [[ ${BASE_IMAGE_NAME} == 'silverblue' ]]; then
        FLATPAKS="gnome_flatpaks/flatpaks"
    else
        FLATPAKS="kde_flatpaks/flatpaks"
    fi
    FLATPAK_LIST="$(curl https://raw.githubusercontent.com/ublue-os/bazzite/main/installer/${FLATPAKS} | tr '\n' ' ')"
    flatpak --system -y install --reinstall --or-update ${FLATPAK_LIST}

alias _swap := _toggle-swap
# Enable swap with zswap
_toggle-swap ACTION="":
    #!/usr/bin/bash
    source /usr/lib/ujust/ujust.sh
    set -euo pipefail
    get_status_token() {
      if grep -qE '^[^#]*[[:space:]]swap[[:space:]]' /etc/fstab 2>/dev/null \
        || { [ -f /etc/crypttab ] && grep -q '^swap ' /etc/crypttab 2>/dev/null; }; then
        echo "enabled"
      else
        echo "disabled"
      fi
    }

    OPTION="{{ ACTION }}"
    if [ "$OPTION" == "status" ]; then
      get_status_token
      exit $?
    fi

    SWAP_STATUS="Disabled"
    if [[ "$(get_status_token)" == "enabled" ]]; then
      SWAP_STATUS="Enabled"
    fi

    if [ "$OPTION" == "help" ]; then
      echo "Usage: ujust toggle-swap <option>"
      echo "  <option>: Specify the option to skip the interactive prompt"
      echo "  Use 'enable' to create a disk-backed swap with zswap"
      echo "  Use 'disable' to remove the swapfile and restore zram"
      exit 0
    elif [ "$OPTION" == "" ]; then
      echo
      if [ "$SWAP_STATUS" == "Enabled" ]; then
        echo -e "${b}Swap Status:${n} ${green}$SWAP_STATUS${n}\n"
      else
        echo -e "${b}Swap Status:${n} ${yellow}$SWAP_STATUS${n}\n"
      fi
      echo "Choose an option:"
      OPTION=$(ugum choose "Enable Swap" "Disable Swap" "Exit without saving")
    fi

    if [[ "$(findmnt -n -o FSTYPE -T /var)" != "btrfs" ]]; then
      echo "Error: /var is not on a btrfs filesystem. This helper only works on btrfs."
      exit 1
    fi

    case "$OPTION" in
      "Enable Swap"*)
        if [ "$SWAP_STATUS" == "Enabled" ]; then
          if [ -f /etc/crypttab ] && sudo grep -q "^swap " /etc/crypttab; then
            echo "Error: An encrypted swapfile is already configured in /etc/crypttab."
            exit 1
          fi
          echo "Error: A swapfile is already configured in /etc/fstab."
          exit 1
        fi
        SIZE=$(ugum input --header "Enter desired swapfile size (e.g., 16G, 32G):" --placeholder "8G" --value "8G")
        if [ -z "$SIZE" ]; then
          echo "Error: No size entered. Aborting."
          exit 1
        fi
        if ! [[ "$SIZE" =~ ^[0-9]+[GM]$ ]]; then
          echo "Error: Invalid format. Use a number followed by G or M (Example: 8G)."
          exit 1
        fi
        NUM="${SIZE%[GM]}"
        UNIT="${SIZE#$NUM}"
        case "${UNIT^^}" in
          G) REQ_BYTES=$((10#$NUM * 1024 * 1024 * 1024)) ;;
          M) REQ_BYTES=$((10#$NUM * 1024 * 1024)) ;;
          *) REQ_BYTES=$NUM ;;
        esac
        ENC_CHOICE=$(ugum choose --header "Encrypt the swapfile?(Note: LUKS encrypted swap is currently not supported)" \
          "No  - Unencrypted" \
          "Yes - Encrypted (random key per boot, no hibernation)")
        ENCRYPTED=false
        if [[ "$ENC_CHOICE" == Yes* ]]; then
          ENCRYPTED=true
        fi
        AVAIL_BYTES=$(df -B1 --output=avail /var | tail -n 1 | tr -d ' ')
        if [ "$REQ_BYTES" -gt "$AVAIL_BYTES" ]; then
          echo "Error: Requested size ($SIZE) exceeds available free space on /var."
          exit 1
        fi
        if ! [ "$REQ_BYTES" -gt 0 ]; then
          echo "Error: Requested size ("$REQ_BYTES") is negative."
          exit 1
        fi
        echo "Checking for existing swap configurations..."
        if ! ugum confirm "Create a ${SIZE} swapfile at /var/swap/swapfile and disable zram?"; then
          echo "Operation cancelled."
          exit 0
        fi
        sudo btrfs subvolume create /var/swap
        sudo semanage fcontext -a -t var_t /var/swap
        sudo restorecon /var/swap
        sudo btrfs filesystem mkswapfile --size "$SIZE" /var/swap/swapfile
        sudo semanage fcontext -a -t swapfile_t /var/swap/swapfile
        sudo restorecon /var/swap/swapfile
        sudo cp /etc/fstab "/etc/fstab.bak.$(date +%Y%m%d%H%M%S)"
        if [ "$ENCRYPTED" = true ]; then
          if [ -f /etc/crypttab ]; then
            sudo cp /etc/crypttab "/etc/crypttab.bak.$(date +%Y%m%d%H%M%S)"
          fi
          echo "swap /var/swap/swapfile /dev/urandom swap,cipher=aes-xts-plain64" | sudo tee -a /etc/crypttab > /dev/null
          echo "/dev/mapper/swap none swap defaults,nofail 0 0" | sudo tee -a /etc/fstab > /dev/null
        else
          echo "/var/swap/swapfile none swap defaults,nofail 0 0" | sudo tee -a /etc/fstab > /dev/null
        fi
        echo -e "# /etc/tmpfiles.d/zswap.conf\nw /sys/module/zswap/parameters/enabled          -    -    -    -    1\nw /sys/module/zswap/parameters/shrinker_enabled -    -    -    -    1\n" | sudo tee /etc/tmpfiles.d/zswap.conf > /dev/null
        echo "" | sudo tee /etc/systemd/zram-generator.conf > /dev/null
        echo "Swap enabled successfully, reboot to take effect"
        echo "You may edit zswap parameters at ${b}/etc/tmpfiles.d/zswap.conf${n}."
        ;;
      "Disable Swap"*)
        if [ "$SWAP_STATUS" == "Disabled" ]; then
          echo "Swap is already disabled."
          exit 1
        fi
        if ! ugum confirm "Disable swapfile, remove zswap config, and restore zram?"; then
          echo "Operation cancelled."
          exit 0
        fi
        sudo cp /etc/fstab "/etc/fstab.bak.$(date +%Y%m%d%H%M%S)"
        if [ -f /etc/crypttab ] && [ -s /etc/crypttab ]; then
          sudo cp /etc/crypttab "/etc/crypttab.bak.$(date +%Y%m%d%H%M%S)"
        fi
        echo "Disabling swap, this may take a while to move swap off disk."
        sudo swapoff /dev/mapper/swap 2>/dev/null || true
        sudo swapoff /var/swap/swapfile 2>/dev/null || true
        sudo systemctl stop systemd-cryptsetup@swap.service 2>/dev/null || true
        sudo rm -f /var/swap/swapfile
        if sudo btrfs subvolume show /var/swap >/dev/null 2>&1; then
          sudo btrfs subvolume delete /var/swap
        fi
        if [ -f /etc/crypttab ] && [ -s /etc/crypttab ]; then
          sudo sed -i '/^swap /d' /etc/crypttab
        fi
        sudo sed -i '\|^/var/swap/swapfile none swap defaults,nofail 0 0$|d' /etc/fstab
        sudo sed -i '\|^/dev/mapper/swap none swap defaults,nofail 0 0$|d' /etc/fstab
        sudo rm -f /etc/tmpfiles.d/zswap.conf
        sudo cp /usr/etc/systemd/zram-generator.conf /etc/systemd/zram-generator.conf
        echo "Swap disabled successfully, reboot to take effect"
        ;;
      *)
        echo "Operation cancelled."
        exit 0
        ;;
    esac

alias toggle-ssh := ssh

# Manage SSH availability. Options: status | enable | disable | start
[group("network")]
ssh ACTION="":
    #!/usr/bin/bash
    source /usr/lib/ujust/ujust.sh
    SSH_STATE="$(systemctl is-enabled sshd 2>/dev/null || true)"
    get_status_token() {
      if [[ -z "$SSH_STATE" ]]; then
        return 1
      elif [[ "$SSH_STATE" == *enabled* ]]; then
        echo "enable"
      elif systemctl is-active --quiet sshd; then
        echo "start"
      else
        echo "disable"
      fi
    }
    OPTION="{{ ACTION }}"
    if [ "$OPTION" == "status" ]; then
      get_status_token
      exit $?
    fi
    # Get hostname and IP address
    HOSTNAME=$(hostname)
    IP_ADDRESS=$(hostname -I | awk '{print $1}') # First IP address
    # Get current SSH status
    SSH_STATUS="Disabled"
    if [[ "$(get_status_token)" == "enable" ]]; then
      SSH_STATUS="Enabled"
    fi
    if [ "$OPTION" == "help" ]; then
      echo "Usage: ujust ssh <option>"
      echo "  <option>: Specify the option to skip the interactive prompt"
      echo "  Use 'enable' to enable SSH on boot"
      echo "  Use 'disable' to disable SSH on boot"
      echo "  Use 'start' to start SSH for this boot only, disabling SSH on boot"
      exit 0
    elif [ "$OPTION" == "" ]; then
      # Display current status
      echo -e "\n${bold}Hostname:${normal} $HOSTNAME"
      echo -e "${bold}IP Address:${normal} $IP_ADDRESS"
      if [ "$SSH_STATUS" == "Enabled" ]; then
        echo -e "${bold}SSH Availability on Boot:${normal} ${green}$SSH_STATUS${normal}\n"
      else
        echo -e "${bold}SSH Availability on Boot:${normal} ${yellow}$SSH_STATUS${normal}\n"
      fi
      # Prompt user for action
      echo "Choose an option:"
      OPTION=$(ugum choose "Enable SSH" "Disable SSH" "Start until restart" "Exit without saving")
    fi
    case "$OPTION" in
      "Enable SSH"|enable)
        echo "Enabling SSH on boot..."
        sudo systemctl enable --now sshd
        echo -e "SSH is now ${green}Enabled${normal}. You can SSH using:"
        echo -e "${bold}${USER}@${IP_ADDRESS}${normal}"
        echo " "
        ;;
      "Disable SSH"|disable)
        echo "Disabling SSH on boot..."
        sudo systemctl disable --now sshd
        echo -e "SSH is now ${yellow}Disabled${normal}."
        echo " "
        ;;
      "Start until restart"|start)
        echo "Starting SSH for this boot only..."
        sudo systemctl disable sshd || exit $?
        sudo systemctl start sshd || exit $?
        echo -e "SSH is now ${green}Running${normal} until restart. You can SSH using:"
        echo -e "${bold}${USER}@${IP_ADDRESS}${normal}"
        echo " "
        ;;
      "Exit without saving"|*)
        echo "No changes made."
        ;;
    esac

alias toggle-reisub := reisub

# Manage REISUB, useful for force rebooting systems when pageflip timeouts and/or other horrible things happen. Options: status | enable | disable
[group("system")]
reisub ACTION="":
    #!/usr/bin/bash
    set -euo pipefail
    source /usr/lib/ujust/ujust.sh
    FILE="/etc/sysctl.d/90-sysrq.conf"
    get_status_token() {
      if [[ -f "$FILE" ]]; then
        echo "enable"
      else
        echo "disable"
      fi
    }
    CURRENT="Disabled"
    if [[ "$(get_status_token)" == "enable" ]]; then
      CURRENT="Enabled"
    fi
    OPTION="{{ ACTION }}"
    if [[ "$OPTION" == "status" ]]; then
      get_status_token
      exit 0
    fi
    if [[ -z "$OPTION" ]]; then
      echo -e "${bold}REISUB keys:${normal} $CURRENT"
      echo ""
      OPTION="$(ugum choose "Enable" "Disable" "Exit without saving")"
    fi
    case "$OPTION" in
      Enable|enable)
        echo "kernel.sysrq = 1" | sudo tee "$FILE" > /dev/null
        sudo systemctl restart systemd-sysctl.service
        echo -e "${bold}${green}Enabled${normal}: kernel.sysrq=1"
        ;;
      Disable|disable)
        sudo rm -f "$FILE"
        sudo systemctl restart systemd-sysctl.service
        echo -e "${red}${bold}Disabled${normal}: kernel.sysrq=1 removed"
        ;;
      *)
        echo "${blue}No changes made.${normal}"
        ;;
    esac

# Regenerate GRUB config, useful in dual-boot scenarios where a second operating system isn't listed
[group("system")]
regenerate-grub:
    #!/usr/bin/bash
    source /usr/libexec/bazzite-boot-remount
    remount_boot_rw
    if [ -d /sys/firmware/efi ]; then
      sudo grub2-mkconfig -o /etc/grub2-efi.cfg
    else
      sudo grub2-mkconfig -o /etc/grub2.cfg
    fi
    remount_boot_ro

# Set GRUB menu timeout and regenerate config. Options: no-timeout | instant | 1-second | 3-seconds | 5-seconds | 10-seconds | custom
[group("system")]
grub-timeout ACTION="":
    #!/usr/bin/bash
    set -euo pipefail
    source /usr/libexec/bazzite-boot-remount
    source /usr/lib/ujust/ujust.sh

    GRUB_FILE="/etc/default/grub"
    GRUB_FILE_EXISTED="false"
    GRUB_FILE_BACKUP=""
    BOOT_REMOUNTED="false"

    print_help() {
      echo "Usage: ujust grub-timeout <option>"
      echo "  <option>: Specify the timeout to skip the interactive prompt"
      echo "  Use 'no-timeout' or '-1' to keep the GRUB menu open until the user makes a choice"
      echo "  Use 'instant' or '0' to skip the GRUB menu. Menu appears with Shift being held."
      echo "  Use '1-second', '3-seconds', '5-seconds', or '10-seconds' for common timeouts"
      echo "  Use 'custom' to enter a custom whole number from 0 to 60 seconds"
    }

    confirm_existing_grub_file() {
      local CONFIRM_CHOICE
      clear
      echo "${bold}Existing GRUB File${normal}"
      echo "$GRUB_FILE already exists."
      echo "Only GRUB_TIMEOUT will be changed temporarily."
      echo "The GRUB config will be regenerated, then the original file will be restored."
      echo "The existing file will not be deleted."
      echo ""
      CONFIRM_CHOICE=$(ugum choose "Continue" "Exit without changes")
      if [[ "$CONFIRM_CHOICE" != "Continue" ]]; then
        echo "No changes made."
        exit 0
      fi
    }

    cleanup() {
      local EXIT_CODE=$?
      if [[ "$GRUB_FILE_EXISTED" == "true" && -n "$GRUB_FILE_BACKUP" && -f "$GRUB_FILE_BACKUP" ]]; then
        echo "Restoring previous $GRUB_FILE..."
        sudo cp -a "$GRUB_FILE_BACKUP" "$GRUB_FILE" || true
        sudo rm -f "$GRUB_FILE_BACKUP"
      else
        echo "Removing temporary $GRUB_FILE..."
        sudo rm -f "$GRUB_FILE" || true
      fi

      if [[ "$BOOT_REMOUNTED" == "true" ]]; then
        remount_boot_ro || true
      fi

      exit "$EXIT_CODE"
    }

    validate_timeout() {
      local TIMEOUT="$1"
      if [[ "$TIMEOUT" =~ ^[0-9]+$ ]] && (( TIMEOUT <= 60 )); then
        return 0
      fi

      return 1
    }

    prompt_custom_timeout() {
      local CUSTOM_TIMEOUT
      while true; do
        read -r -p "Enter GRUB timeout in seconds (0-60): " CUSTOM_TIMEOUT || exit 1
        if validate_timeout "$CUSTOM_TIMEOUT" >/dev/null; then
          TIMEOUT="$CUSTOM_TIMEOUT"
          return 0
        fi

        echo "Please enter a whole number from 0 to 60 seconds." >&2
      done
    }

    set_timeout_from_option() {
      local OPTION_LOWER
      OPTION_LOWER="$(echo "$1" | tr '[:upper:]' '[:lower:]')"

      case "$OPTION_LOWER" in
        "no timeout (-1)"|no-timeout|never|-1)
          TIMEOUT="-1"
          ;;
        "skip menu (0 seconds - menu appears with shift being held)"|instant|0)
          TIMEOUT="0"
          ;;
        "1 second"|1-second|1-seconds|1)
          TIMEOUT="1"
          ;;
        "3 seconds"|3-seconds|3-second|3)
          TIMEOUT="3"
          ;;
        "5 seconds"|5-seconds|5-second|5)
          TIMEOUT="5"
          ;;
        "10 seconds"|10-seconds|10-second|10)
          TIMEOUT="10"
          ;;
        "custom timeout"|custom)
          prompt_custom_timeout
          ;;
        help)
          print_help
          exit 0
          ;;
        "exit without changes"|exit)
          exit 0
          ;;
        *)
          if [[ "$OPTION_LOWER" == "-1" ]]; then
            TIMEOUT="-1"
          elif validate_timeout "$OPTION_LOWER" >/dev/null; then
            TIMEOUT="$OPTION_LOWER"
          else
            echo "Invalid timeout option: $1" >&2
            print_help
            exit 1
          fi
          ;;
      esac
    }

    OPTION="{{ ACTION }}"
    if [[ -z "$OPTION" ]]; then
      echo "${bold}GRUB Timeout${normal}"
      echo "Choose how long GRUB should wait before booting the default entry."
      echo "This will regenerate the GRUB config."
      OPTION=$(ugum choose "No Timeout (-1)" "Skip Menu (0 seconds - Menu appears with Shift being held)" "1 Second" "3 Seconds" "5 Seconds" "10 Seconds" "Custom Timeout" "Exit without changes")
    fi

    TIMEOUT=""
    set_timeout_from_option "$OPTION"

    if [[ -e "$GRUB_FILE" ]]; then
      confirm_existing_grub_file
    fi

    trap cleanup EXIT

    if sudo test -e "$GRUB_FILE"; then
      GRUB_FILE_EXISTED="true"
      GRUB_FILE_BACKUP="$(mktemp)"
      sudo cp -a "$GRUB_FILE" "$GRUB_FILE_BACKUP"
    fi

    remount_boot_rw
    BOOT_REMOUNTED="true"

    echo "Writing temporary GRUB_TIMEOUT=$TIMEOUT to $GRUB_FILE..."
    if sudo test -e "$GRUB_FILE" && sudo grep -q '^GRUB_TIMEOUT=' "$GRUB_FILE"; then
      sudo sed -i "s/^GRUB_TIMEOUT=.*/GRUB_TIMEOUT=$TIMEOUT/" "$GRUB_FILE"
    else
      printf 'GRUB_TIMEOUT=%s\n' "$TIMEOUT" | sudo tee -a "$GRUB_FILE"
    fi

    echo "Regenerating GRUB config..."
    if [ -d /sys/firmware/efi ]; then
      sudo grub2-mkconfig -o /etc/grub2-efi.cfg
    else
      sudo grub2-mkconfig -o /etc/grub2.cfg
    fi

    case "$TIMEOUT" in
      -1)
        echo "GRUB timeout has been set to wait until the user makes a choice in the generated config."
        ;;
      0)
        echo "GRUB timeout has been set to skip the menu. Menu appears with Shift being held."
        ;;
      *)
        echo "GRUB timeout has been set to $TIMEOUT seconds in the generated config."
        ;;
    esac

# Configure grub bootmenu visibility. Pass action 'help' for more info. Options: hide | unhide | show. Pairing: hide = Hide After Successful Boot | unhide = Same except when Dual Booting | show = Always Show Grub
[group("system")]
configure-grub ACTION="":
    #!/usr/bin/bash
    source /usr/libexec/bazzite-boot-remount
    source /usr/lib/ujust/ujust.sh
    # Function to display usage/help with some color
    print_help() {
      echo -e "Usage: ujust configure-grub <option>"
      echo
      echo -e "Where <option> can be:"
      echo -e "  ${bold}${cyan}hide${normal} = GRUB is hidden after a successful boot, even for dual-boot setups."
      echo -e "  ${bold}${yellow}unhide${normal} = GRUB is hidden after a successful boot, but it will show if dual-booting."
      echo -e "  ${bold}${green}show${normal} = GRUB always shows on boot."
      echo
      echo "If <option> is omitted, you will be prompted to choose interactively."
    }
    # Function to get the current GRUB menu_auto_hide setting and explain it
    get_current_setting() {
      local CURRENT_SETTING
      if sudo grub2-editenv - list | grep -q '^menu_auto_hide='; then
        CURRENT_SETTING=$(sudo grub2-editenv - list | awk -F= '/menu_auto_hide/ {print $2}')
      else
        CURRENT_SETTING=""
      fi
      if [ -z "$CURRENT_SETTING" ]; then
        echo "Current GRUB menu_auto_hide setting: ${bold}${red}Not Set (default to 0)${normal}"
        echo "Explanation:"
        echo "  - ${bold}0${normal}: GRUB always shows on boot."
        return 0
      else
        case "$CURRENT_SETTING" in
          0)
            echo "Current GRUB menu_auto_hide setting: ${bold}${green}0 (Always Show)${normal}"
            echo "Explanation:"
            echo "  - ${bold}0${normal}: GRUB always shows on boot."
            ;;
          1)
            echo "Current GRUB menu_auto_hide setting: ${bold}${yellow}1 (Hide After Successful Boot, except when Dual Booting)${normal}"
            echo "Explanation:"
            echo "  - ${bold}1${normal}: GRUB is hidden after a successful boot, but it will show if dual-booting."
            ;;
          2)
            echo "Current GRUB menu_auto_hide setting: ${bold}${cyan}2 (Hide After Successful Boot)${normal}"
            echo "Explanation:"
            echo "  - ${bold}2${normal}: GRUB is hidden after a successful boot, even for dual-boot setups."
            ;;
          *)
            echo "Current GRUB menu_auto_hide setting: ${bold}${red}Unknown${normal}"
            echo "Explanation:"
            echo "  - This setting is unrecognized. Reset it to 0, 1, or 2."
            ;;
        esac
      fi
    }
    # Interactive menu for choosing the new behavior
    interactive_menu() {
      local options=(
        "Hide After Successful Boot (menu_auto_hide=2)"
        "Same except when Dual Booting (menu_auto_hide=1)"
        "Always Show Grub (unset menu_auto_hide)"
        "Exit without changes"
      )
      local choice
      choice=$(ugum choose "${options[@]}")
      echo "$choice"
    }
    # Function to apply the selected setting
    apply_setting() {
      local selected_option="$1"
      remount_boot_rw
      # Support the interactive strings as well as short commands
      case "$(echo "$selected_option" | tr '[:upper:]' '[:lower:]')" in
        *"(menu_auto_hide=2)"*|hide)
          sudo grub2-editenv - set menu_auto_hide=2
          echo "GRUB menu is now set to ${bold}${cyan}Hide After Successful Boot${normal}."
          ;;
        *"(menu_auto_hide=1)"*|unhide)
          sudo grub2-editenv - set menu_auto_hide=1
          echo "GRUB menu is now set to ${bold}${yellow}Hide After Successful Boot except when Dual Booting${normal}."
          ;;
        *"(unset menu_auto_hide)"*|show)
          sudo grub2-editenv - unset menu_auto_hide
          echo "GRUB menu is now set to ${bold}${green}Always Show${normal}."
          ;;
        *"exit without changes"*|exit)
          echo "${bold}No changes were made. Exiting...${normal}"
          ;;
        help)
          print_help
          ;;
        *)
          echo "${bold}${red}Invalid option selected. No changes were made.${normal}"
          ;;
      esac
      remount_boot_ro
    }
    OPTION="{{ ACTION }}"   # from “configure-grub ACTION=...”
    if [ "$OPTION" == "help" ]; then
      print_help
      exit 0
    fi
    get_current_setting
    echo
    # If no ACTION was passed, go interactive
    if [ -z "$OPTION" ]; then
      NEW_SETTING=$(interactive_menu)
      if [ -n "$NEW_SETTING" ]; then
        apply_setting "$NEW_SETTING"
      else
        echo "${bold}No changes were made.${normal}"
      fi
    else
      apply_setting "$OPTION"
    fi

# Toggle a ramoops config to save panic messages across crashes
[group("system")]
toggle-save-panics ACTION="":
    #!/usr/bin/bash
    source /usr/lib/ujust/ujust.sh

    if [[ -e /etc/modules-load.d/ramoops.conf ]]; then
        STATUS=Enabled
    else
        STATUS=Disabled
    fi

    OPTION="{{ ACTION }}"
    if [ "$OPTION" == "help" ]; then
      echo "Usage: ujust toggle-save-panics <option>"
      echo "  <option>: Specify the option to skip the interactive prompt"
      echo "  Use 'status' to print the current portal status"
      echo "  Use 'enable' to enable ramoops"
      echo "  Use 'disable' to disable ramoops"
      exit 0
    elif [ "$OPTION" == "status" ]; then
      if [ "$STATUS" == "Enabled" ]; then
        echo "enable"
      else
        echo "disable"
      fi
      exit 0
    elif [ "$OPTION" == "" ]; then
      echo Ramoops is a kernel module that will save panic information across a reboot and allow it to be
      echo recovered for debugging.  Panic messages will be written to /var/lib/systemd/pstore.
      echo
      if [ "$STATUS" == "Enabled" ]; then
        echo -e "${bold}ramoops configuration:${normal} ${green}$STATUS${normal}\n"
      else
        echo -e "${bold}ramoops configuration:${normal} ${yellow}$STATUS${normal}\n"
      fi

      OPTION=$(ugum choose "Enable ramoops" "Disable ramoops" "Exit without saving")
    fi

    case "$OPTION" in
      "Enable ramoops"|enable)
        echo "Enabling ramoops..."
        echo
        echo "kernel.panic = 5" | sudo tee /etc/sysctl.d/99-panic.conf > /dev/null
        echo "options ramoops mem_name=ramoops mem_size=0x10000 record_size=0x4000" | \
          sudo tee /etc/modprobe.d/ramoops.conf > /dev/null
        echo "ramoops" | sudo tee /etc/modules-load.d/ramoops.conf > /dev/null
        sudo rpm-ostree kargs \
          --append-if-missing="reserve_mem=64K:4096:ramoops" \
          --append-if-missing="pstore.backend=ramoops"
        ;;
      "Disable ramoops"|disable)
        echo "Disabling ramoops..."
        echo
        sudo rm -f /etc/sysctl.d/99-panic.conf
        sudo rm -f /etc/modprobe.d/ramoops.conf
        sudo rm -f /etc/modules-load.d/ramoops.conf
        sudo rpm-ostree kargs \
          --delete-if-present="reserve_mem=64K:4096:ramoops" \
          --delete-if-present="pstore.backend=ramoops"
        ;;
      "Exit without saving"|*)
        echo "No changes made."
        ;;
    esac

# Add user to "input" group required by certain controller drivers. Options: status | add | remove
[group("hardware")]
add-user-to-input-group ACTION="":
    #!/usr/bin/bash
    get_status_token() {
      if id -nG "$USER" | tr ' ' '\n' | grep -qx "input"; then
        echo "add"
      else
        echo "remove"
      fi
    }
    get_current_status() {
      if [[ "$(get_status_token)" == "add" ]]; then
        echo "Added"
      else
        echo "Not Added"
      fi
    }
    add_user_to_input_group() {
      if ! grep -q "input" /etc/group; then
        sudo bash -c 'grep "input" /lib/group >> /etc/group'
      fi
      sudo usermod -a -G input "$USER"
    }
    remove_user_from_input_group() {
      if grep -q "input" /etc/group; then
        sudo gpasswd -d "$USER" input 2>/dev/null || true
      fi
    }
    OPTION="{{ ACTION }}"
    if [[ "$OPTION" == "help" ]]; then
      echo "Usage: ujust add-user-to-input-group <option>"
      echo "  <option>: Specify the quick option to skip the prompt"
      echo "  Use 'status' to print the current portal token"
      echo "  Use 'add' to add the current user to the input group"
      echo "  Use 'remove' to remove the current user from the input group"
      exit 0
    elif [[ "$OPTION" == "status" ]]; then
      get_status_token
      exit $?
    elif [[ -z "$OPTION" ]]; then
      echo "Current status: $(get_current_status)"
      OPTION=$(ugum choose "Add" "Remove" "Exit without changes")
      case "$OPTION" in
        "Add")
          add_user_to_input_group
          ;;
        "Remove")
          remove_user_from_input_group
          ;;
        *)
          echo "No changes made."
          ;;
      esac
      exit 0
    elif [[ "$OPTION" == "remove" ]]; then
      remove_user_from_input_group
      exit 0
    fi
    add_user_to_input_group

alias toggle-automounting := automounting

# Manage automounting of labeled BTRFS/EXT4 partitions under /run/media/system. Options: status | enable | disable
[group("automounting")]
automounting ACTION="":
    #!/usr/bin/bash
    source /usr/lib/ujust/ujust.sh
    get_status_token() {
      if [[ -L /etc/systemd/system/multi-user.target.wants/ublue-os-media-automount.service ]]; then
        echo "enable"
      else
        echo "disable"
      fi
    }
    get_current_status() {
      if [[ "$(get_status_token)" == "enable" ]]; then
        echo "Enabled"
      else
        echo "Disabled"
      fi
    }
    enable_automounting() {
      pkexec /usr/bin/bash -lc '
        set -eo pipefail
        rm -f /etc/udev/rules.d/99-media-automount.rules
        if systemctl cat ublue-os-media-automount.service >/dev/null 2>&1; then
          systemctl enable --now ublue-os-media-automount.service
        fi
      '
    }
    disable_automounting_action() {
      pkexec /usr/bin/bash -lc '
        set -eo pipefail
        rm -f /etc/udev/rules.d/99-media-automount.rules
        if systemctl cat ublue-os-media-automount.service >/dev/null 2>&1; then
          systemctl disable ublue-os-media-automount.service
        fi
      '
    }
    OPTION="{{ ACTION }}"
    if [[ "$OPTION" == "help" ]]; then
      echo "Usage: ujust automounting <option>"
      echo "  <option>: Specify the quick option to skip the prompt"
      echo "  Use 'status' to print the current portal token"
      echo "  Use 'enable' to enable automounting"
      echo "  Use 'disable' to disable automounting"
      exit 0
    elif [[ "$OPTION" == "status" ]]; then
      get_status_token
      exit $?
    elif [[ -z "$OPTION" ]]; then
      echo "Current status: $(get_current_status)"
      OPTION=$(ugum choose "Enable" "Disable" "Exit without changes")
      case "$OPTION" in
        "Enable")
          enable_automounting
          ;;
        "Disable")
          disable_automounting_action
          ;;
        *)
          echo "No changes made."
          ;;
      esac
      exit 0
    elif [[ "$OPTION" == "disable" ]]; then
      disable_automounting_action
      exit 0
    fi
    enable_automounting

# Enable framework automounting udev rules.
[group("automounting")]
enable-framework-automount:
    #!/usr/bin/pkexec /usr/bin/bash
    set -eo pipefail
    rm -f /etc/udev/rules.d/99-framework-steam-automount.rules

# Disable framework automounting udev rules.
[group("automounting")]
disable-framework-automount:
    #!/usr/bin/pkexec /usr/bin/bash
    set -eo pipefail
    ln -sf /dev/null /etc/udev/rules.d/99-framework-steam-automount.rules

alias toggle-steamos-automount := steamos-automount

# Manage SteamOS automount. Options: status | enable | disable
[group("automounting")]
steamos-automount ACTION="":
    #!/usr/bin/bash
    source /usr/lib/ujust/ujust.sh
    RULE_FILE="/etc/udev/rules.d/99-steamos-automount.rules"
    get_status_token() {
      if [[ -L "$RULE_FILE" ]] && [[ "$(readlink "$RULE_FILE")" == "/dev/null" ]]; then
        echo "disable"
      else
        echo "enable"
      fi
    }
    get_current_status() {
      if [[ "$(get_status_token)" == "enable" ]]; then
        echo "Enabled"
      else
        echo "Disabled"
      fi
    }
    enable_steamos_automount() {
      pkexec rm -f "$RULE_FILE"
    }
    disable_steamos_automount_action() {
      pkexec ln -sf /dev/null "$RULE_FILE"
    }
    OPTION="{{ ACTION }}"
    if [[ "$OPTION" == "help" ]]; then
      echo "Usage: ujust steamos-automount <option>"
      echo "  <option>: Specify the quick option to skip the prompt"
      echo "  Use 'status' to print the current portal token"
      echo "  Use 'enable' to enable SteamOS automount"
      echo "  Use 'disable' to disable SteamOS automount"
      exit 0
    elif [[ "$OPTION" == "status" ]]; then
      get_status_token
      exit $?
    elif [[ -z "$OPTION" ]]; then
      echo "Current status: $(get_current_status)"
      OPTION=$(ugum choose "Enable" "Disable" "Exit without changes")
      case "$OPTION" in
        "Enable")
          enable_steamos_automount
          ;;
        "Disable")
          disable_steamos_automount_action
          ;;
        *)
          echo "No changes made."
          ;;
      esac
      exit 0
    elif [[ "$OPTION" == "disable" ]]; then
      disable_steamos_automount_action
      exit 0
    fi
    enable_steamos_automount

# Disable all partition automounting. This might increase boot times.
[group("automounting")]
disable-automount-all:
    @pkexec --keep-cwd ujust disable-framework-automount automounting disable steamos-automount disable

# Enable all automounting.
[group("automounting")]
enable-automount-all:
    @pkexec --keep-cwd ujust enable-framework-automount automounting enable steamos-automount enable

alias enable-tailscale := tailscale

# Enable support for Tailscale. Options: status | enable | disable
[group("network")]
tailscale ACTION="":
    #!/usr/bin/bash
    source /usr/lib/ujust/ujust.sh
    TAILSCALE_STATE="$(systemctl is-enabled tailscaled.service 2>/dev/null || true)"
    get_status_token() {
      if [[ -z "$TAILSCALE_STATE" ]]; then
        return 1
      elif [[ "$TAILSCALE_STATE" == "enabled" ]]; then
        echo "enable"
      else
        echo "disable"
      fi
    }
    get_current_status() {
      if [[ "$(get_status_token)" == "enable" ]]; then
        echo "${green}${bold}Enabled${normal}"
      else
        echo "${yellow}${bold}Disabled${normal}"
      fi
    }
    OPTION="{{ ACTION }}"
    if [[ "$OPTION" == "help" ]]; then
      echo "Usage: ujust tailscale <option>"
      echo "  <option>: Specify the quick option to skip the prompt"
      echo "  Use 'status' to print the current portal token"
      echo "  Use 'enable' to enable Tailscale"
      echo "  Use 'disable' to disable Tailscale"
      exit 0
    elif [[ "$OPTION" == "status" ]]; then
      get_status_token
      exit $?
    elif [[ -z "$OPTION" ]]; then
      echo "${bold}Tailscale${normal}"
      echo "Current status: $(get_current_status)"
      OPTION=$(ugum choose "Enable" "Disable" "Exit without changes")
    fi
    case "$OPTION" in
      Enable|enable)
        sudo systemctl enable --now tailscaled.service
        ;;
      Disable|disable)
        sudo systemctl disable --now tailscaled.service
        ;;
      *)
        echo "No changes made."
        ;;
    esac

# Enable Framework Fan Control
[group("hardware")]
enable-framework-fan-control:
    systemctl enable --now fw-fanctrl.service

# Configure watchdog (default: enabled, recovers the system in the event of a malfunction)
[group("system")]
configure-watchdog ACTION="":
    #!/usr/bin/bash
    source /usr/lib/ujust/ujust.sh
    OPTION={{ ACTION }}
    get_status_token() {
      if [[ "$(cat /proc/cmdline)" =~ (nowatchdog|modprobe\.blacklist=(iTCO_wdt|sp5100_tco)) ]]; then
        echo "disable"
      else
        echo "enable"
      fi
    }
    get_current_status() {
      WATCHDOG_STATE="$(rpm-ostree kargs)"
      if [[ "$WATCHDOG_STATE" =~ (nowatchdog|modprobe\.blacklist=(iTCO_wdt|sp5100_tco)) ]]; then
        echo "${yellow}${bold}Disabled${normal}"
      else
        echo "${green}${bold}Enabled${normal}"
      fi
    }
    if [ "$OPTION" == "help" ]; then
      echo "Usage: ujust configure-watchdog <option>"
      echo "  <option>: Specify the quick option to skip the prompt"
      echo "  Use 'enable' to select Enable Watchdog"
      echo "  Use 'disable' to select Disable Watchdog"
      exit 0
    elif [ "$OPTION" == "status" ]; then
      get_status_token
      exit 0
    elif [ "$OPTION" == "" ]; then
      echo "${bold}Watchdog configuration${normal}"
      echo "Having the watchdog enabled will let it recover the system in the event of a malfunction, however"
      echo "disabling the watchdog can give a potential performance improvement due to fewer interrupts"
      echo "Watchdog is $(get_current_status)"
      OPTION=$(Choose "Enable Watchdog" "Disable Watchdog")
    fi
    if [[ "${OPTION,,}" =~ ^enable ]]; then
      CPU_MODEL=$(lscpu --json | jq -r '."lscpu"[7]."data"')
      WATCHDOG_KARGS="--delete-if-present=nowatchdog"
      if [[ "$CPU_MODEL" =~ "Intel" ]]; then
        WATCHDOG_KARGS="$WATCHDOG_KARGS --delete-if-present=modprobe.blacklist=iTCO_wdt"
      elif [[ "$CPU_MODEL" =~ "AMD" ]]; then
        WATCHDOG_KARGS="$WATCHDOG_KARGS --delete-if-present=modprobe.blacklist=sp5100_tco"
      fi
      rpm-ostree kargs $WATCHDOG_KARGS
    elif [[ "${OPTION,,}" =~ ^disable ]]; then
      CPU_MODEL=$(lscpu --json | jq -r '."lscpu"[7]."data"')
      WATCHDOG_KARGS="--append-if-missing=nowatchdog"
      if [[ "$CPU_MODEL" =~ "Intel" ]]; then
        WATCHDOG_KARGS="$WATCHDOG_KARGS --append-if-missing=modprobe.blacklist=iTCO_wdt"
      elif [[ "$CPU_MODEL" =~ "AMD" ]]; then
        WATCHDOG_KARGS="$WATCHDOG_KARGS --append-if-missing=modprobe.blacklist=sp5100_tco"
      fi
      rpm-ostree kargs $WATCHDOG_KARGS
    fi

# Configure AMD HDMI 2.1 (default: disabled, enables additional HDMI 2.1 features on AMD GPUs)
[group("hardware")]
configure-amd-hdmi21 ACTION="":
    #!/usr/bin/bash
    source /usr/lib/ujust/ujust.sh
    OPTION={{ ACTION }}
    get_status_token() {
      if [[ "$(cat /proc/cmdline)" =~ amdgpu\.dcfeaturemask=0x402 ]]; then
        echo "enable"
      else
        echo "disable"
      fi
    }
    get_current_status() {
      AMD_HDMI21_STATE="$(rpm-ostree kargs)"
      if [[ "$AMD_HDMI21_STATE" =~ amdgpu\.dcfeaturemask=0x402 ]]; then
        echo "${green}${bold}Enabled${normal}"
      else
        echo "${yellow}${bold}Disabled${normal}"
      fi
    }
    if [ "$OPTION" == "help" ]; then
      echo "Usage: ujust configure-amd-hdmi21 <option>"
      echo "  <option>: Specify the quick option to skip the prompt"
      echo "  Use 'status' to print the current status"
      echo "  Use 'enable' to select Enable AMD HDMI 2.1"
      echo "  Use 'disable' to select Disable AMD HDMI 2.1"
      exit 0
    elif [ "$OPTION" == "status" ]; then
      get_status_token
      exit 0
    elif [ "$OPTION" == "" ]; then
      echo "${bold}AMD HDMI 2.1 configuration${normal}"
      echo "Enabling this sets amdgpu.dcfeaturemask=0x402, which unlocks additional FreeSync"
      echo "functionality on AMD GPUs, however it may cause flickering or instability on some displays"
      echo "AMD HDMI 2.1 is $(get_current_status)"
      OPTION=$(Choose "Enable AMD HDMI 2.1" "Disable AMD HDMI 2.1")
    fi
    if [[ "${OPTION,,}" =~ ^enable ]]; then
      if [[ "$(rpm-ostree kargs)" =~ "amdgpu.dcfeaturemask" ]]; then
        echo "Kernel argument already present or has conflicts, aborting..."
        sleep 5
        exit 1
      fi
      rpm-ostree kargs --append-if-missing=amdgpu.dcfeaturemask=0x402
    elif [[ "${OPTION,,}" =~ ^disable ]]; then
      rpm-ostree kargs --delete-if-present=amdgpu.dcfeaturemask=0x402
    fi

# Configure snapshotting for /var/home
[group("system")]
configure-snapshots ACTION="":
    #!/usr/bin/bash
    source /usr/lib/ujust/ujust.sh
    OPTION={{ ACTION }}
    get_status_token() {
      configs="$(sed -n 's/^SNAPPER_CONFIGS="\([^"]*\)".*/\1/p' /etc/sysconfig/snapper 2>/dev/null || true)"
      if [[ " $configs " == *" root "* ]]; then
        echo "enable"
      else
        echo "disable"
      fi
    }
    get_current_status() {
      if [[ "$(get_status_token)" == "enable" ]]; then
        echo "${green}${bold}Enabled${normal}"
      else
        echo "${yellow}${bold}Disabled${normal}"
      fi
    }
    if [ "$OPTION" == "help" ]; then
      echo "Usage: ujust configure-snapshots <option>"
      echo "  <option>: Specify the quick option to skip the prompt"
      echo "  Use 'status' to print the current status"
      echo "  Use 'enable' to enable snapshotting of /var/home"
      echo "  Use 'disable' to disable snapshotting of /var/home"
      echo "  Use 'wipe' to disable snapshotting and remove all automatic snapshots of /var/home"
      exit 0
    elif [ "$OPTION" == "status" ]; then
      get_status_token
      exit 0
    elif [ "$OPTION" == "" ]; then
      echo "${bold}Snapper setup and configuration${normal}"
      echo "Current status: $(get_current_status)"
      OPTION=$(Choose "Enable Snapper" "Disable Snapper" "Wipe Snapper config and automatic snapshots")
    fi
    if [[ "${OPTION,,}" =~ ^enable ]]; then
      /usr/libexec/bazzite-snapper-config enable
    elif [[ "${OPTION,,}" =~ ^disable ]]; then
      /usr/libexec/bazzite-snapper-config disable
    elif [[ "${OPTION,,}" =~ ^wipe ]]; then
      /usr/libexec/bazzite-snapper-config wipe
    fi

# Configure Windows/Mac-like US international keyboard layout dead keys behavior
[group("system")]
configure-us-intl-dead-keys:
    #!/usr/bin/bash
    source /usr/lib/ujust/ujust.sh
    INPUT_MODULE_ENV_FILE="$HOME/.config/environment.d/90-fcitx.conf"
    XCOMPOSE_FILE="$HOME/.XCompose"
    XCOMPOSE_REMOTE_LOCATION="https://raw.githubusercontent.com/raelgc/win_us_intl/refs/heads/master/.XCompose"
    CURRENT="Not applied"
    CURRENT_COLOR=${red}
    if [[ -f "${INPUT_MODULE_ENV_FILE}" && -f "${XCOMPOSE_FILE}" ]]; then
        CURRENT="Applied"
        CURRENT_COLOR=${green}
    fi
    if [[ -z "$OPTION" ]]; then
        echo -e "US international dead keys behavior override: ${bold}${CURRENT_COLOR}${CURRENT}${normal}"
        echo ""
        echo "Applies a Windows/Mac-like behavior for US international keyboard layouts with dead keys."
        echo "When enabled, dead keys will produce accented characters directly (e.g., ' + e = é)."
        echo "This sets the fcitx input method (XMODIFIERS/XCOMPOSEFILE) and downloads a custom .XCompose file."
        echo "GTK/Qt/SDL IM module env vars are intentionally not set; apps use the native Wayland"
        echo "input method protocol via the compositor (KWin virtual keyboard) instead."
        echo ""
        echo "This requires the \"US International with dead keys\" input method keyboard layout to be selected"
        echo "in your system settings and will only take effect after a logout/restart."
        echo ""
        echo "Some flatpak applications (e.g. Discord) may not respect this setting due to sandboxing limitations."
        echo "Use the override option in this script to apply the env variables and mount the"
        echo "compose file into those applications."
        echo ""
        OPTION="$(ugum choose "Apply to user" "Remove from user" "Apply to flatpak environment" "Remove from flatpak environment" "Exit without saving")"
    fi
    case "$OPTION" in
        "Apply to user")
            curl -fsSL "${XCOMPOSE_REMOTE_LOCATION}" -o "${XCOMPOSE_FILE}"
            mkdir -p "$(dirname "${INPUT_MODULE_ENV_FILE}")"
            cat > "${INPUT_MODULE_ENV_FILE}" <<-EOF
    export XMODIFIERS=@im=fcitx
    export XCOMPOSEFILE=$HOME/.XCompose
    EOF
            echo "Please logout/restart for changes to take effect."
            ;;
        "Remove from user")
            rm -f "${INPUT_MODULE_ENV_FILE}" "${XCOMPOSE_FILE}"
            echo -e "US international dead keys behavior override ${bold}${red}removed${normal}."
            echo "Please logout/restart for changes to take effect."
            ;;
        "Apply to flatpak environment")
            SELECTION=$(flatpak list --columns=name,application | fzf)
            APP_ID=$(echo "${SELECTION}" | awk -F'\t' '{print $2}')
            if [[ -z "${APP_ID}" ]]; then
              echo "No app selected. Aborting."
              exit 0
            fi
            flatpak override --user --env=XMODIFIERS=@im=fcitx "${APP_ID}"
            flatpak override --user --env=XCOMPOSEFILE=$HOME/.XCompose "${APP_ID}"
            flatpak override --user --filesystem="$HOME/.XCompose:ro" "${APP_ID}"
            echo -e "Flatpak environment overrides ${bold}${green}applied${normal} to ${bold}${APP_ID}${normal}"
            ;;
        "Remove from flatpak environment")
            SELECTION=$(flatpak list --columns=name,application | fzf)
            APP_ID=$(echo "${SELECTION}" | awk -F'\t' '{print $2}')
            if [[ -z "${APP_ID}" ]]; then
              echo "No app selected. Aborting."
              exit 0
            fi
            # The IM module unsets also clean up overrides applied by older recipe versions.
            flatpak override --user --unset-env=GTK_IM_MODULE "${APP_ID}"
            flatpak override --user --unset-env=QT_IM_MODULE "${APP_ID}"
            flatpak override --user --unset-env=SDL_IM_MODULE "${APP_ID}"
            flatpak override --user --unset-env=XMODIFIERS "${APP_ID}"
            flatpak override --user --unset-env=XCOMPOSEFILE "${APP_ID}"
            flatpak override --user --nofilesystem="$HOME/.XCompose" "${APP_ID}"
            echo -e "Flatpak environment overrides ${bold}${red}removed${normal} from ${bold}${APP_ID}${normal}"
            ;;
        *)
            echo "No changes made."
            ;;
    esac

# Enable a Bluefin-style CLI experience
[group("development")]
bazzite-cli ACTION="":
    #!/usr/bin/bash
    #shellcheck disable=SC2154

    set -eou pipefail

    # Source libujust for colors/ugum
    source /usr/lib/ujust/ujust.sh
    OPTION="{{ ACTION }}"

    # Exit Handling
    function Exiting(){
        printf "%s%sExiting...%s\n" "${red}" "${bold}" "${normal}"
        printf "Rerun script with %s%sujust bazzite-cli%s\n" "${blue}" "${bold}" "${normal}"
        exit 0
    }

    # Trap function
    function ctrl_c(){
        printf "\nSignal SIGINT caught\n"
        Exiting
    }

    # Brew Bundle Install
    function brew-bundle(){
    echo 'Installing bling from Homebrew 🍻🍻🍻'
    brew bundle --file /usr/share/ublue-os/homebrew/bazzite-cli.Brewfile --verbose
    }

    # Check if bling is already sourced
    function check-bling() {
    shell="$1"
    if [[ "${shell}" == "fish" ]]; then
        line=$(grep -n "source /usr/share/bazzite-cli/bling.fish" \
            "${XDG_CONFIG_HOME:-$HOME/.config}/fish/config.fish" \
            | grep -Eo '^[^:]+')
        if [[ -n "${line}" ]]; then
            return 1;
        fi
        return 0;
    elif [[ "${shell}" == "zsh" ]]; then
        line=$(grep -n "source /usr/share/bazzite-cli/bling.sh" \
            "${ZDOTDIR:-$HOME}/.zshrc" \
            | grep -Eo '^[^:]+')
        if [[ -n "${line}" ]]; then
            return 1;
        fi
        return 0;
    elif [[ "${shell}" == "bash" ]]; then
        line=$(grep -n "source /usr/share/bazzite-cli/bling.sh" \
            "${HOME}/.bashrc" \
            | grep -Eo '^[^:]+')
        if [[ -n "${line}" ]]; then
            return 1;
        fi
        return 0;
    else
        echo 'Unknown Shell ... You are on your own'
        exit 1;
    fi
    }

    # Add Bling
    function add-bling(){
    shell="$1"
    if ! brew-bundle; then
        Exiting
    fi
    echo 'Setting up your Shell 🐚🐚🐚'
    if [[ "${shell}" == "fish" ]]; then
        echo 'Adding bling to your config.fish 🐟🐟🐟'
        cat<<-EOF >> "${XDG_CONFIG_HOME:-$HOME/.config}/fish/config.fish"
    ### bling.fish source start
    test -f /usr/share/bazzite-cli/bling.fish && source /usr/share/bazzite-cli/bling.fish
    ### bling.fish source end
    EOF
    elif [[ "${shell}" == "zsh" ]]; then
        echo 'Adding bling to your .zshrc 💤💤💤'
        cat<<-EOF >> "${ZDOTDIR:-$HOME}/.zshrc"
    ### bling.sh source start
    test -f /usr/share/bazzite-cli/bling.sh && source /usr/share/bazzite-cli/bling.sh
    ### bling.sh source end
    EOF
    elif [[ "${shell}" == "bash" ]]; then
        echo 'Adding bling to your .bashrc 💥💥💥'
        cat<<-EOF >> "${HOME}/.bashrc"
    ### bling.sh source start
    test -f /usr/share/bazzite-cli/bling.sh && source /usr/share/bazzite-cli/bling.sh
    ### bling.sh source end
    EOF
    else
        echo 'Unknown Shell ... You are on your own'
    fi
    }

    # Remove bling, handle if old method
    function remove-bling(){
    shell="$1"
    local line=""
    if [[ "${shell}" == "fish" ]]; then
        sed -i '/### bling.fish source start/,/### bling.fish source end/d' \
            "${XDG_CONFIG_HOME:-$HOME/.config}/fish/config.fish" \
            || \
            { line=$(grep -n "source /usr/share/bazzite-cli/bling.fish" \
            "${XDG_CONFIG_HOME:-$HOME/.config}/fish/config.fish" \
            | grep -Eo '^[^:]+' | head -n1) && [[ -n "${line}" ]] && sed -i "${line}"d \
            "${XDG_CONFIG_HOME:-$HOME/.config}/fish/config.fish"; }
    elif [[ "${shell}" == "zsh" ]]; then
        sed -i '/### bling.sh source start/,/### bling.sh source end/d' \
            "${ZDOTDIR:-$HOME}/.zshrc" \
            || \
            { line=$(grep -n "source /usr/share/bazzite-cli/bling.sh" \
            "${ZDOTDIR:-$HOME}/.zshrc" \
            | grep -Eo '^[^:]+' | head -n1) && [[ -n "${line}" ]] && sed -i "${line}"d \
            "${ZDOTDIR:-$HOME}/.zshrc"; }
    elif [[ "${shell}" == "bash" ]]; then
        sed -i '/### bling.sh source start/,/### bling.sh source end/d' \
            "${HOME}/.bashrc" \
            || \
            { line=$(grep -n "source /usr/share/bazzite-cli/bling.sh" \
            "${HOME}/.bashrc" \
            | grep -Eo '^[^:]+' | head -n1) && [[ -n "${line}" ]] && sed -i "${line}"d \
            "${HOME}/.bashrc"; }
    fi
    }

    # Main function.
    function main(){

    # Get Shell
    shell=$(basename "$SHELL")
    reentry="$1"

    # ugum enable/disable
    if [[ -n "${OPTION}" ]]; then
        CHOICE="${OPTION,,}"
    else
        clear
        if [[ -n "${reentry:-}" ]]; then
            printf "%s%s%s\n\n" "${bold}" "$reentry" "$normal"
        fi

        # Check if bling is enabled and display
        printf "Shell:\t%s%s%s%s\n" "${green}" "${bold}" "${shell}" "${normal}"
        if ! check-bling "${shell}"; then
            printf "Bling:\t%s%sEnabled%s\n" "${green}" "${bold}" "${normal}"
        else
            printf "Bling:\t%s%sDisabled%s\n" "${red}" "${bold}" "${normal}"
        fi

        CHOICE=$(Choose enable disable cancel)
    fi

    # Enable/Disable. Recurse if bad option.
    if [[ "${CHOICE}" == "enable" ]]; then
        if check-bling "${shell}"; then
            trap ctrl_c SIGINT
            add-bling "${shell}"
            printf "%s%sInstallation Complete%s ... please close and reopen your terminal!" "${green}" "${bold}" "${normal}"
        elif [[ -n "${OPTION}" ]]; then
            printf "%s%sBling is already configured ...%s\n" "${yellow}" "${bold}" "${normal}"
        else
            main "Bling is already configured ..."
        fi
    elif [[ "${CHOICE}" == "disable" ]]; then
        if check-bling "${shell}"; then
            if [[ -n "${OPTION}" ]]; then
                printf "%s%sBling is not yet configured ...%s\n" "${yellow}" "${bold}" "${normal}"
            else
                main "Bling is not yet configured ..."
            fi
        else
            remove-bling "${shell}"
            trap ctrl_c SIGINT
            printf "%s%sBling Removed%s ... please close and reopen your terminal\n" "${red}" "${bold}" "${normal}"
        fi
    else
        Exiting
    fi
    }

    # Entrypoint
    case "${OPTION,,}" in
      enable|disable|"")
        main ""
        ;;
      help)
        echo "Usage: ujust bazzite-cli <option>"
        echo "  <option>: Specify the quick option to skip the prompt"
        echo "  Use 'enable' to enable Bazzite CLI shell enhancements"
        echo "  Use 'disable' to disable Bazzite CLI shell enhancements"
        ;;
      *)
        echo "Invalid option: $OPTION"
        echo "Usage: ujust bazzite-cli [enable|disable]"
        exit 1
        ;;
    esac

# Run a one minute system benchmark
[group("utilities")]
benchmark:
    echo 'Running a 1 minute benchmark ...'
    cd /tmp && stress-ng --matrix 0 -t 1m --times

alias toggle-password-feedback := password-feedback

# Manage password prompt feedback in terminal, where sudo password prompts will display asterisks when enabled. Options: on | off
[group("development")]
password-feedback ACTION="":
    #!/usr/bin/bash
    source /usr/lib/ujust/ujust.sh
    PWFEEDBACK_FILE="/etc/sudoers.d/enable-pwfeedback"
    OPTION={{ ACTION }}
    if [ "$OPTION" = "help" ]; then
      echo "Usage: ujust password-feedback <option>"
      echo "  <option>: Specify the quick option to skip the toggle behavior"
      echo "  Use 'on' to show password asterisks in sudo prompts"
      echo "  Use 'off' to hide password asterisks in sudo prompts"
      exit 0
    elif [ -z "$OPTION" ]; then
      OPTION=$(ugum choose "Show password asterisks" "Hide password asterisks" "Exit without changes")
      case "$OPTION" in
        "Show password asterisks")
          OPTION="on"
          ;;
        "Hide password asterisks")
          OPTION="off"
          ;;
        *)
          echo "No changes made."
          exit 0
          ;;
      esac
    fi
    if [ "$OPTION" = "on" ]; then
      echo 'Defaults pwfeedback' | sudo tee $PWFEEDBACK_FILE
      echo "enabled, restart terminal to see changes"
    elif [ "$OPTION" = "off" ]; then
      sudo rm -f $PWFEEDBACK_FILE
      echo "disabled pwfeedback. restart your terminal to see changes"
    elif sudo test -f $PWFEEDBACK_FILE; then
      sudo rm -f $PWFEEDBACK_FILE
      echo "disabled pwfeedback. restart your terminal to see changes"
    else
      echo 'Defaults pwfeedback' | sudo tee $PWFEEDBACK_FILE
      echo "enabled, restart terminal to see changes"
    fi

alias toggle-global-fsr4 := global-fsr4

# Manage global Proton FSR4 upgrade on RDNA4 GPUs; upgrades FSR 3.1+ → FSR 4 on Proton 10 or GE 10-25 or later. Options: enable | disable
[group("gaming")]
global-fsr4 ACTION="":
    #!/usr/bin/bash
    set -euo pipefail
    source /usr/lib/ujust/ujust.sh

    FILE="$HOME/.config/environment.d/99-proton-fsr4.conf"

    CURRENT="Disabled"
    if [[ -f "$FILE" ]]; then
        CURRENT="Enabled"
    fi

    OPTION="{{ ACTION }}"
    if [[ -z "$OPTION" ]]; then
        echo -e "${bold}Global FSR4 (RDNA4):${normal} $CURRENT"
        echo ""
        echo "Enables Proton's FSR4 upgrade path on RDNA4 GPUs (e.g. RX 9070 XT)."
        echo "When enabled, Proton can upgrade games using FSR 3.1+ to FSR 4"
        echo "and automatically fetch the required FSR4 DLL."
        echo ""
        OPTION="$(ugum choose "Enable" "Disable" "Exit without saving")"
    fi

    case "$OPTION" in
        Enable|enable)
            mkdir -p "$HOME/.config/environment.d"
            echo "PROTON_FSR4_UPGRADE=1" > "$FILE"
            echo -e "${green}${bold}Enabled${normal}: PROTON_FSR4_UPGRADE=1"
            ;;
        Disable|disable)
            rm -f "$FILE"
            echo -e "${red}${bold}Disabled${normal}: PROTON_FSR4_UPGRADE removed"
            ;;
        *)
            echo "No changes made."
            ;;
    esac

alias toggle-global-fsr4-rdna3 := global-fsr4-rdna3

# Manage global Proton FSR4 upgrade on RDNA3 GPUs; upgrades FSR 3.1+ → FSR 4, only compatible with Proton GE, Proton EM, or similar forks. Options: enable | disable
[group("gaming")]
global-fsr4-rdna3 ACTION="":
    #!/usr/bin/bash
    set -euo pipefail
    source /usr/lib/ujust/ujust.sh

    FILE="$HOME/.config/environment.d/99-proton-fsr4-rdna3.conf"

    CURRENT="Disabled"
    if [[ -f "$FILE" ]]; then
        CURRENT="Enabled"
    fi

    OPTION="{{ ACTION }}"
    if [[ -z "$OPTION" ]]; then
        echo -e "${bold}Global FSR4 (RDNA3):${normal} $CURRENT"
        echo ""
        echo "Enables Proton's FSR4 upgrade path on RDNA3 GPUs (e.g. RX 7900 XTX)."
        echo "When enabled, Proton can upgrade games using FSR 3.1+ to FSR 4 (FP8 Emulation)"
        echo "and automatically fetch the required FSR4 DLL."
        echo ""
        echo -e "${bold}Note:${normal} This is only compatible with Proton GE, Proton EM, or similar forks."
        echo ""
        OPTION="$(ugum choose "Enable" "Disable" "Exit without saving")"
    fi

    case "$OPTION" in
        Enable|enable)
            mkdir -p "$HOME/.config/environment.d"
            echo "PROTON_FSR4_RDNA3_UPGRADE=1" > "$FILE"
            echo -e "${green}${bold}Enabled${normal}: PROTON_FSR4_RDNA3_UPGRADE=1"
            ;;
        Disable|disable)
            rm -f "$FILE"
            echo -e "${red}${bold}Disabled${normal}: PROTON_FSR4_RDNA3_UPGRADE removed"
            ;;
        *)
            echo "No changes made."
            ;;
    esac

# Manage global Proton DLSS upgrade; updates DLSS DLLs for Proton. Options: enable | disable
[group("gaming")]
global-dlss ACTION="":
    #!/usr/bin/bash
    set -euo pipefail
    source /usr/lib/ujust/ujust.sh
    FILE="$HOME/.config/environment.d/99-proton-dlss.conf"
    CURRENT="Disabled"
    if [[ -f "$FILE" ]]; then
        CURRENT="Enabled"
    fi
    OPTION="{{ ACTION }}"
    if [[ -z "$OPTION" ]]; then
        echo -e "${bold}Global DLSS Upgrade:${normal} $CURRENT"
        echo ""
        echo "Enables Proton to use the latest NVIDIA DLSS runtime/DLLs."
        echo "Automatically fetches and replaces DLSS DLLs."
        echo "Only compatible with Proton GE, Proton EM, or similar forks."
        echo ""
        OPTION="$(ugum choose "Enable" "Disable" "Exit without saving")"
    fi
    case "$OPTION" in
        Enable|enable)
            mkdir -p "$HOME/.config/environment.d"
            echo "PROTON_DLSS_UPGRADE=1" > "$FILE"
            echo -e "${green}${bold}Enabled${normal}: PROTON_DLSS_UPGRADE=1"
            echo "You may need to restart Steam for changes to take effect."
            ;;
        Disable|disable)
            rm -f "$FILE"
            echo -e "${red}${bold}Disabled${normal}: PROTON_DLSS_UPGRADE removed"
            ;;
        *)
            echo "No changes made."
            ;;
    esac

# Toggle whether Steam launches with the -steamdeck flag, which causes Big Picture / Game Mode to emulate Steam Deck behavior. Disabling this can prevent games from forcing Steam Deck-specific assets, such as lower-resolution textures.
[group("gaming")]
_toggle-steamdeck-alias:
    #!/usr/bin/bash
    # Toggles whether Steam presents the system as a Steam Deck via -steamdeck
    override_flag="$HOME/.config/bazzite/disable_steamdeck_flag"
    session_dir="$HOME/.config/gamescope-session-plus/sessions.d"
    session_file="$session_dir/steam"
    mkdir -p "$(dirname "$override_flag")"
    mkdir -p "$session_dir"
    cat > "$session_file" <<'EOF'
    DECK_OVERRIDE_FLAG="$HOME/.config/bazzite/disable_steamdeck_flag"
    if [[ ! -f "$DECK_OVERRIDE_FLAG" ]]; then
      export CLIENTCMD="steam -gamepadui -steamos3 -steampal -steamdeck"
    else
      export CLIENTCMD="steam -gamepadui -steamos3 -steampal"
    fi
    EOF
    current_status="Enabled"
    if [[ -f "$override_flag" ]]; then
      current_status="Disabled"
    fi
    echo -e "\nCurrent Steam Deck presentation mode: $current_status\n"
    CHOICE=$(ugum choose \
      "Present as Steam Deck (Enable -steamdeck)" \
      "Do Not Present as Steam Deck (Disable -steamdeck)" \
      "Exit without changes")
    case "$CHOICE" in
      "Present as Steam Deck (Enable -steamdeck)")
        if [[ -f "$override_flag" ]]; then
          rm -f "$override_flag"
          echo -e "\nSteam Deck presentation ENABLED. (-steamdeck will be passed to Steam)\n"
          echo "Reboot your system for the change to take effect."
        else
          echo -e "\nAlready enabled.\n"
        fi
        ;;
      "Do Not Present as Steam Deck (Disable -steamdeck)")
        touch "$override_flag"
        echo -e "\nSteam Deck presentation DISABLED. (-steamdeck will NOT be passed to Steam)\n"
        echo "Reboot your system for the change to take effect."
        ;;
      "Exit without changes")
        echo "No changes made."
        ;;
      *)
        echo "Invalid choice. Exiting."
        ;;
    esac

# get logs for this boot and last boot, cleanly output in terminal as pastebin links, to simplify troubleshooting and issue reporting.
[group("utilities")]
get-logs:
    #!/bin/bash
    set -euo pipefail
    source /usr/lib/ujust/ujust.sh
    check_url_accessible() {
      url=$1
     if curl --connect-timeout 10 --max-time 15 --silent --head  --output /dev/null "$url" ; then
         return 0
     else
         echo "URL $url is not reachable."
         return 1
     fi
    }
    if ! check_url_accessible https://centos.org/; then
      echo "Could not upload logs. Please check your internet connection and try again."
      exit 7
    fi
    echo -e "${red}${bold}Generating and uploading system information and logs for Bazzite Support...${normal}"
    echo " "
    # Upload system status information
    system_information=$({
      echo "rpm-ostree status"
      echo "-----------------"
      rpm-ostree status
      echo
      echo "fastfetch"
      echo "---------"
      \fastfetch --config none --logo none --pipe --structure-disabled colors
    } | fpaste 2>/dev/null)
    echo -e "${bold}System Information:${normal} $system_information"
    echo " "
    # Get logs for this boot
    this_boot_logs=$(journalctl -b | fpaste 2>/dev/null)
    echo -e "${bold}Logs This Boot:${normal} $this_boot_logs"
    echo " "
    # Get logs for last boot
    last_boot_logs=$(journalctl -b -1 | fpaste 2>/dev/null)
    echo -e "${bold}Logs Last Boot:${normal} $last_boot_logs"
    echo " "
    # Concatenate all outputs and copy to clipboard
    {
      echo "System Information: $system_information"
      echo "Logs This Boot: $this_boot_logs"
      echo
      echo "Logs Last Boot: $last_boot_logs"
    } | wl-copy
    echo -e "${lightgreen}${bold}Logs and system information have been uploaded, and the links have been copied to your clipboard.\nPlease provide them to Bazzite Support for further help.${normal}"
