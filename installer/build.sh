#!/usr/bin/bash
# Ref: https://github.com/ondrejbudai/bootc-isos/blob/3b3a185e4a57947f57baf53d2be5aee469274f98/bazzite/src/build.sh

set -exo pipefail

{ export PS4='+( ${BASH_SOURCE}:${LINENO} ): ${FUNCNAME[0]:+${FUNCNAME[0]}(): }'; } 2>/dev/null

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_IMAGE=${BASE_IMAGE:?}
INSTALL_IMAGE_PAYLOAD=${INSTALL_IMAGE_PAYLOAD:?}
FLATPAK_DIR_SHORTNAME=${FLATPAK_DIR_SHORTNAME:?}

# Create the directory that /root is symlinked to
mkdir -p "$(realpath /root)"

# bwrap tries to write /proc/sys/user/max_user_namespaces which is mounted as ro
# so we need to remount it as rw
mount -o remount,rw /proc/sys

# Install flatpaks
curl --retry 3 -Lo /etc/flatpak/remotes.d/flathub.flatpakrepo https://dl.flathub.org/repo/flathub.flatpakrepo
xargs -r flatpak install -y --noninteractive <"/src/$FLATPAK_DIR_SHORTNAME/flatpaks"

# Pull the container image to be installed
if mountpoint -q /usr/lib/containers/storage; then
    # We load our image from the host container storage if possible
    podman save --format oci-archive "$INSTALL_IMAGE_PAYLOAD" | podman load --storage-opt additionalimagestore=''
else
    podman pull "$INSTALL_IMAGE_PAYLOAD"
fi

# Determine desktop environment
if [[ ${BASE_IMAGE} == *-gnome* ]]; then
    desktop_env="gnome"
else
    desktop_env="kde"
fi

# Copy system files
echo "Copying shared system files..."
cp -a /src/system_files/shared/. /

if [[ "$desktop_env" == "gnome" ]]; then
    echo "Copying GNOME-specific system files..."
    cp -a /src/system_files/gnome/. /
elif [[ "$desktop_env" == "kde" ]]; then
    echo "Copying KDE-specific system files..."
    cp -a /src/system_files/kde/. /
fi

# Run the preinitramfs hook
"$SCRIPT_DIR/titanoboa_hook_preinitramfs.sh"

# Install dracut-live and regenerate the initramfs
dnf install -y dracut-live
kernel=$(kernel-install list --json pretty | jq -r '.[] | select(.has_kernel == true) | .version')
DRACUT_NO_XATTR=1 dracut -v --force --reproducible --no-hostonly \
    --add "dmsquash-live dmsquash-live-autooverlay" \
    "/usr/lib/modules/${kernel}/initramfs.img" "${kernel}"

# Install livesys-scripts and configure them
dnf install -y livesys-scripts
if [[ ${BASE_IMAGE} == *-gnome* ]]; then
    sed -i "s/^livesys_session=.*/livesys_session=gnome/" /etc/sysconfig/livesys
else
    sed -i "s/^livesys_session=.*/livesys_session=kde/" /etc/sysconfig/livesys
fi
systemctl enable livesys.service livesys-late.service

# Run the postrootfs hook
"$SCRIPT_DIR/titanoboa_hook_postrootfs.sh"

# Copy system files
echo "Copying overrides of system files..."
cp -af /src/system_files/overrides/. /

# image-builder needs gcdx64.efi
dnf install -y grub2-efi-x64-cdboot

# image-builder expects the EFI directory to be in /boot/efi
mkdir -p /boot/efi
cp -av /usr/lib/efi/*/*/EFI /boot/efi/

# Copy in the iso config for image-builder
mkdir -p /usr/lib/bootc-image-builder
cp /src/iso.yaml /usr/lib/bootc-image-builder/iso.yaml

if [[ $(arch) == "x86_64" ]]; then
  dnf -y install memtest86+
  # MokManager expects its binary in EFI/BOOT on removable media.
  # https://github.com/ublue-os/titanoboa/issues/155
  cp -av /boot/efi/EFI/fedora/mmx64.efi /boot/efi/EFI/BOOT/mmx64.efi
  cp -av "/usr/lib64/memtest86+/memtest86+x64.efi" /boot/efi/EFI/BOOT
  # we don't need it
  rm /boot/memtest86+x64.bin
  yq -i '
    .grub2.entries += [
      {
        "name": "Memory Test (memtest86+) (Turn off Secure Boot in BIOS/UEFI Firmware Settings)",
        "linux": "/EFI/BOOT/memtest86+x64.efi"
      }
    ] | (.grub2.entries[].name, .grub2.entries[].linux) style="double"
  ' /usr/lib/bootc-image-builder/iso.yaml
fi

# debug remove me
cat /usr/lib/bootc-image-builder/iso.yaml

# Remove fallback efi
cp -v /boot/efi/EFI/fedora/grubx64.efi /boot/efi/EFI/BOOT/fbx64.efi # NOTE: remove this line if breaks bootloader

# Set the timezone to UTC
rm -f /etc/localtime
systemd-firstboot --timezone UTC

# / in a booted live ISO is an overlayfs with upperdir pointed somewhere under /run
# This means that /var/tmp is also technically under /run.
# /run is of course a tmpfs, but set with quite a small size.
# ostree needs quite a lot of space on /var/tmp for temporary files so /run is not enough.
# Mount a larger tmpfs to /var/tmp at boot time to avoid this issue.
rm -rf /var/tmp
mkdir /var/tmp
cat >/etc/systemd/system/var-tmp.mount <<'EOF'
[Unit]
Description=Larger tmpfs for /var/tmp on live system

[Mount]
What=tmpfs
Where=/var/tmp
Type=tmpfs
Options=size=50%%,nr_inodes=1m,x-systemd.graceful-option=usrquota

[Install]
WantedBy=local-fs.target
EOF
systemctl enable var-tmp.mount

# Mount /var/lib/flatpak as readonly.
# This is in order to ensure the files dont get tainted when installing them in disk.
cat >/etc/systemd/system/var-lib-flatpak.mount <<'EOF'
[Mount]
Type=none
What=/var/lib/flatpak
Where=/var/lib/flatpak
Options=bind,ro

[Install]
WantedBy=multi-user.target
EOF
systemctl enable var-lib-flatpak.mount

# systemd-tmpfiles fails to label the install target when /mnt is a symlink
rm /mnt
mkdir /mnt

# Clean up dnf cache to save space
dnf clean all
