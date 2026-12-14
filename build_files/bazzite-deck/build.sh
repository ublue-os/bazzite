#!/usr/bin/env bash
#
# Orchestration script for the deck build of Bazzite.
#
set -xeuo pipefail

echo "--- Starting deck build ---"

cp --archive --verbose --force \
    /tmp/system_files/deck/shared/* \
    /tmp/system_files/deck/"$BASE_IMAGE_NAME"/* \
    /

case "${IMAGE_BRANCH}" in
    testing|unstable)
        printf '\n' >> /usr/share/bazzite-portal/tools.yml
        cat /tmp/system_files/deck/portal-tools/tools-deck.yml >> /usr/share/bazzite-portal/tools.yml
        ;;
esac

/ctx/bazzite-deck/01-configure-desktop.sh
/ctx/bazzite-deck/02-install-packages.sh
/ctx/bazzite-deck/03-install-gamescope-session.sh
/ctx/bazzite-deck/04-finalize.sh
