#!/usr/bin/python3
"""Open the new Bazzite Portal from launchers made for the old one.

Steam shortcuts and scripts created for the old Portal run
`yafti_gtk.py /usr/share/yafti/yafti.yml [--action-id ID]`. Both files are
gone, so this keeps them working: drop the old config file, keep the
requested tool and start the new Portal.
"""
import os
import sys

PORTAL = "/usr/bin/bazzite-portal"


def portal_args(argv):
    """Keep only --action-id; the new Portal rejects the old arguments."""
    args = []
    rest = iter(argv)
    for arg in rest:
        if arg == "--action-id":
            action = next(rest, "")
            if action:
                args = ["--action-id", action]
        elif arg.startswith("--action-id=") and len(arg) > len("--action-id="):
            args = [arg]
    return args


if __name__ == "__main__":
    os.execv(PORTAL, [PORTAL, *portal_args(sys.argv[1:])])
