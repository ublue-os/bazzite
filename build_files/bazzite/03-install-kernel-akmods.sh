#!/usr/bin/env bash
#
# Install kernel packages and akmods, bypassing dracut/rpm-ostree triggers.
#
set -xeuo pipefail

echo "::group::Install kernel akmods"
trap 'echo "::endgroup::"' EXIT

# -- Create shims to bypass kernel install triggers --
# Create shim scripts to prevent kernel installation from triggering dracut
# and rpm-ostree, allowing the build to progress with minimal impact.
echo "==> Creating kernel install shims..."

pushd /usr/lib/kernel/install.d
    mv -f 05-rpmostree.install 05-rpmostree.install.bak
    mv -f 50-dracut.install 50-dracut.install.bak
    printf '%s\n' '#!/bin/sh' 'exit 0' > 05-rpmostree.install
    printf '%s\n' '#!/bin/sh' 'exit 0' > 50-dracut.install
    chmod +x 05-rpmostree.install 50-dracut.install
popd

# -- Remove existing kernel packages --
# Erase all existing kernel-related packages to avoid conflicts.
echo "==> Removing existing kernel packages..."
declare -a KERNEL_PACKAGES=(
    "kernel"
    "kernel-core"
    "kernel-modules"
    "kernel-modules-core"
    "kernel-modules-extra"
    "kernel-tools-libs"
    "kernel-tools"
)

for pkg in "${KERNEL_PACKAGES[@]}"; do
    if rpm --query "${pkg}" > /dev/null 2>&1; then
        echo "    Erasing '${pkg}'..."
        rpm --erase "${pkg}" --nodeps
    else
        echo "    Skipping '${pkg}': not installed."
    fi
done

# -- Cleanup leftover modules --
# Remove leftover module directories not covered by kernel-* packages.
echo "==> Cleaning up leftover modules..."
rm -rf /usr/lib/modules

# -- Install kernel packages --
# Install kernel RPMs from /tmp/kernel-rpms using dnf5.
echo "==> Installing kernel packages..."
dnf5 -y install \
    /tmp/kernel-rpms/kernel-[0-9]*.rpm \
    /tmp/kernel-rpms/kernel-core-*.rpm \
    /tmp/kernel-rpms/kernel-modules-*.rpm \
    /tmp/kernel-rpms/kernel-devel-*.rpm

# -- Versionlock kernel packages --
# Prevent kernel packages from being updated by dnf.
echo "==> Version locking kernel packages..."
dnf5 versionlock add \
    kernel \
    kernel-devel \
    kernel-devel-matched \
    kernel-core \
    kernel-modules

# -- Install common akmods --
# Install common kernel module RPMs (KVMFR, OpenRazer, v4l2loopback, etc.).
echo "==> Installing common akmods..."
/ctx/tools/install-kmods \
    /tmp/rpms/{common,kmods}/*kvmfr*.rpm \
    /tmp/rpms/{common,kmods}/*openrazer*.rpm \
    /tmp/rpms/{common,kmods}/*v4l2loopback*.rpm \
    /tmp/rpms/{common,kmods}/*xone*.rpm \
    /tmp/rpms/{common,kmods}/*zenergy*.rpm \
    /tmp/rpms/{common,kmods}/*nct6687d*.rpm \
    /tmp/rpms/{common,kmods}/*wl*.rpm

# -- Install extra akmods --
# Install extra kernel module RPMs (zenergy, gcadapter, evdi, etc.).
echo "==> Installing extra akmods..."
/ctx/tools/install-kmods \
    /tmp/rpms/{extra,kmods-extra}/*gcadapter*.rpm \
    /tmp/rpms/{extra,kmods-extra}/*evdi*.rpm \
    /tmp/rpms/{extra,kmods-extra}/*kvmfr*.rpm \
    /tmp/rpms/{extra,kmods-extra}/*new-lg4ff*.rpm \
    /tmp/rpms/{extra,kmods-extra}/*hid-tmff2*.rpm \
    /tmp/rpms/{extra,kmods-extra}/*t150-driver*.rpm \
    /tmp/rpms/{extra,kmods-extra}/*hid-fanatecff*.rpm \
    /tmp/rpms/{extra,kmods-extra}/*ryzen_smu*.rpm \
    /tmp/rpms/{extra,kmods-extra}/*sc0710*.rpm \
    /tmp/rpms/{extra,kmods-extra}/*system76*.rpm \
    /tmp/rpms/{extra,kmods-extra}/*vhba*.rpm \
    /tmp/rpms/{extra,kmods-extra}/*trueforce*.rpm \
    /tmp/rpms/{extra,kmods-extra}/*ayaneo*.rpm \
    /tmp/rpms/{extra,kmods-extra}/*hori*.rpm

# -- Restore original kernel install.d scripts --
# Move the backed-up install scripts back to their original names.
echo "==> Restoring original kernel install.d scripts..."

pushd /usr/lib/kernel/install.d
    mv -f 05-rpmostree.install.bak 05-rpmostree.install
    mv -f 50-dracut.install.bak 50-dracut.install
popd
