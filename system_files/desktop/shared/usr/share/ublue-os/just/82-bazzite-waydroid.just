# vim: set ft=make :

alias setup-waydroid := configure-waydroid

# Launch Waydroid configuration helper. Options: init | configure | gpu | integration | reset | helper
[group("apps")]
configure-waydroid ACTION="":
    #!/usr/bin/bash
    source /usr/lib/ujust/ujust.sh
    IMAGE_INFO="/usr/share/ublue-os/image-info.json"
    IMAGE_NAME=$(jq -r '."image-name"' < $IMAGE_INFO)
    OPTION={{ ACTION }}
    # Bazzite's NVIDIA images replace stock Waydroid (waydroid-nvidia). Two of the
    # options below do not apply there: the graphics stack is installed by
    # waydroid-nvidia-setup, and rebinding a render node breaks that stack.
    WAYDROID_NVIDIA=0
    command -v waydroid-nvidia-setup >/dev/null 2>&1 && WAYDROID_NVIDIA=1
    if [ "$OPTION" == "help" ]; then
      echo "Usage: ujust configure-waydroid <option>"
      echo "  <option>: Specify the quick option to skip the prompt"
      echo "  Use 'init' to select Initialize Waydroid"
      echo "  Use 'configure' to select Configure Waydroid"
      if [[ $WAYDROID_NVIDIA == 0 ]]; then
        echo "  Use 'gpu' to choose Select GPU for Waydroid"
      fi
      echo "  Use 'integration' to enable desktop window integration for Waydroid"
      echo "  Use 'reset' to reset Waydroid"
      echo "  Use 'helper' to install waydroid-helper (https://github.com/waydroid-helper/waydroid-helper)"
      exit 0
    elif [ "$OPTION" == "" ]; then
      echo "${bold}Waydroid Setup${normal}"
      echo "Please read the $(Urllink "https://docs.bazzite.gg/Installing_and_Managing_Software/Waydroid_Setup_Guide/" "Waydroid setup documentation") before continuing"
      if [[ $WAYDROID_NVIDIA == 1 ]]; then
        OPTION=$(Choose "Initialize Waydroid" "Configure Waydroid" "Reset Waydroid (also removes waydroid-related files from user folder)" "Install waydroid-helper (https://github.com/waydroid-helper/waydroid-helper)")
      else
        OPTION=$(Choose "Initialize Waydroid" "Configure Waydroid" "Select GPU for Waydroid" "Reset Waydroid (also removes waydroid-related files from user folder)" "Install waydroid-helper (https://github.com/waydroid-helper/waydroid-helper)")
      fi
    fi
    if [[ "${OPTION,,}" =~ ^init ]]; then
      if [[ ! $IMAGE_NAME =~ "deck" && ! $IMAGE_NAME =~ "ally" ]]; then
        # Enable but do not start: `waydroid init` below downloads the images the
        # container needs, and on NVIDIA images waydroid-nvidia-setup has to run
        # before the first start.
        sudo systemctl enable waydroid-container
      fi
      echo "This might take a bit, please be patient"
      sudo waydroid init -c 'https://ota.waydro.id/system' -v 'https://ota.waydro.id/vendor'
      sudo restorecon -R /var/lib/waydroid
      if [[ $WAYDROID_NVIDIA == 1 ]]; then
        # The NVIDIA images replace the guest graphics stack. Without this step
        # Waydroid stays on the iGPU/software renderer (slow apps) or, on
        # NVIDIA-only systems, SurfaceFlinger crash-loops. The setup needs the
        # container stopped: its vendor.img is loop-mounted while it runs.
        echo "NVIDIA image detected, installing the NVIDIA graphics stack for Waydroid"
        sudo systemctl stop waydroid-container 2>/dev/null || true
        sudo waydroid-nvidia-setup
      fi
      if [[ ! $IMAGE_NAME =~ "deck" && ! $IMAGE_NAME =~ "ally" ]]; then
        sudo systemctl start waydroid-container
      fi
      mkdir -p ~/.local/share/applications
      cp /usr/share/applications/waydroid-container-restart.desktop ~/.local/share/applications
      echo "Waydroid has been initialized, please run waydroid once before you Configure Waydroid"
    elif [[ "${OPTION,,}" =~ ^configure ]]; then
      git clone https://github.com/ublue-os/waydroid_script.git --depth 1 /tmp/waydroid_script
      python -m venv /tmp/waydroid_script/venv
      source /tmp/waydroid_script/venv/bin/activate
      sudo pip install -r /tmp/waydroid_script/requirements.txt
      sudo /tmp/waydroid_script/main.py
      deactivate
      sudo rm -rf /tmp/waydroid_script
    elif [[ "${OPTION,,}" =~ gpu ]]; then
      if [[ $WAYDROID_NVIDIA == 1 ]]; then
        echo "${bold}This image ships waydroid-nvidia${normal}"
        echo "Selecting a GPU here only rebinds a render node inside the container; it does"
        echo "not configure the NVIDIA graphics stack and leaves Waydroid on a black screen."
        echo "Use 'ujust configure-waydroid init' on a fresh install, or"
        echo "'sudo waydroid-nvidia-setup' on an existing one."
        exit 1
      fi
      sudo /usr/bin/waydroid-choose-gpu
    elif [[ "${OPTION,,}" =~ integration ]]; then
      waydroid prop set persist.waydroid.multi_windows true
    elif [[ "${OPTION,,}" =~ ^reset ]]; then
      echo "Resetting Waydroid"
      bash -c 'sudo rm -rf /var/lib/waydroid /home/.waydroid ~/waydroid ~/.share/waydroid ~/.local/share/applications/*aydroid* ~/.local/share/waydroid'
      echo "Waydroid has been reset"
    elif [[ "${OPTION,,}" =~ helper ]]; then
      echo "Installing waydroid-helper"
      if grep -q 'it.mijorus.gearlever' <<< $(flatpak list); then
          wget \
              $(curl -s https://api.github.com/repos/waydroid-helper/waydroid-helper/releases/latest | \
              jq -r ".assets[] | select(.name | endswith(\"x86_64.AppImage\")) | .browser_download_url") \
              -O $HOME/Downloads/waydroid-helper.AppImage
          chmod +x $HOME/Downloads/waydroid-helper.AppImage
          echo "Download complete, add it to your app menu via Gear Lever"
          flatpak run it.mijorus.gearlever $HOME/Downloads/waydroid-helper.AppImage
      else
          wget \
              $(curl -s https://api.github.com/repos/waydroid-helper/waydroid-helper/releases/latest | \
              jq -r ".assets[] | select(.name | endswith(\"x86_64.AppImage\")) | .browser_download_url") \
              -O $HOME/Desktop/waydroid-helper.AppImage
          chmod +x $HOME/Desktop/waydroid-helper.AppImage
          echo "Install complete, it has been added to your Desktop"
      fi
    fi
