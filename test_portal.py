"""Portal integration tests. Run with: python3 -m pytest test_portal.py -v"""

import json
import os
from pathlib import Path
import re
import shutil
import subprocess

import pytest
import yaml


ROOT = Path(__file__).parent
SYSTEM_FILES = ROOT / "system_files"
PORTAL = SYSTEM_FILES / "portal"


def run_build_script(name, branch, desktop, source, destination):
    script = (ROOT / "build_files" / name / "build.sh").read_text()
    # Stub child build steps; run the real copy, removal and catalog assembly.
    script = re.sub(r"^/ctx/.*$", ":", script, flags=re.MULTILINE)
    script = script.replace("/tmp/system_files/", f"{source}/")
    for path in ("/usr/share/bazzite-portal", "/usr/share/yafti", "/etc/skel"):
        script = script.replace(f" {path}", f" {destination}{path}")
    result = subprocess.run(
        ["bash", "-c", """
cp() {
    local args=("$@")
    if [[ "${args[-1]}" == / ]]; then
        args[-1]="$TEST_ROOT"
    fi
    command cp "${args[@]}"
}
""" + script],
        env=dict(os.environ, IMAGE_BRANCH=branch, BASE_IMAGE_NAME=desktop,
                 TEST_ROOT=str(destination)),
        capture_output=True, text=True,
    )
    assert result.returncode == 0, result.stderr


@pytest.mark.parametrize("branch", ["main", "stable", "testing", "unstable", "custom"])
@pytest.mark.parametrize("desktop", ["kinoite", "silverblue"])
@pytest.mark.parametrize("deck,nvidia", [(False, False), (True, False),
                                         (False, True), (True, True)])
def test_portal_image_overlays(tmp_path, branch, desktop, deck, nvidia):
    source = tmp_path / "source"
    destination = tmp_path / "image"
    source.mkdir()
    destination.mkdir()
    (source / "overrides/usr").mkdir(parents=True)
    (source / "portal").symlink_to(PORTAL, target_is_directory=True)
    baseline = {}
    for variant, image in (("desktop", "shared"), ("desktop", desktop),
                           ("nvidia", "shared")):
        for overlay in (PORTAL / (image if variant == "desktop" else "nvidia")).rglob("*"):
            if not overlay.is_file():
                continue
            relative = overlay.relative_to(PORTAL / (image if variant == "desktop" else "nvidia"))
            original = SYSTEM_FILES / variant / image / relative
            if original.is_file():
                baseline[relative] = original.read_bytes()
                target = source / variant / image / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(original, target)
    for relative in ("etc/skel/.config/autostart/bazzite-portal.desktop",
                     "usr/share/yafti/yafti.yml"):
        original = SYSTEM_FILES / "desktop/shared" / relative
        baseline[Path(relative)] = original.read_bytes()
        target = source / "desktop/shared" / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(original, target)
    for variant in ("desktop", "deck", "nvidia"):
        for image in ("shared", desktop):
            marker = source / variant / image / "usr/share" / f"{variant}-marker"
            marker.parent.mkdir(parents=True, exist_ok=True)
            marker.touch()
        if variant != "desktop":
            (source / variant / "portal-tools").symlink_to(
                SYSTEM_FILES / variant / "portal-tools", target_is_directory=True,
            )

    run_build_script("bazzite", branch, desktop, source, destination)
    if deck:
        run_build_script("bazzite-deck", branch, desktop, source, destination)
    if nvidia:
        run_build_script("bazzite-nvidia", branch, desktop, source, destination)

    nightly = branch in ("testing", "unstable")
    assert (destination / "usr/libexec/bazzite-portal-migrate").is_file() == nightly
    assert (destination / "usr/share/yafti/yafti.yml").exists() != nightly
    assert (destination / "etc/skel/.config/autostart/bazzite-portal.desktop").exists() != nightly
    catalog = destination / "usr/share/bazzite-portal/tools.yml"
    assert catalog.exists() == nightly
    config = json.loads((destination / "usr/lib/uupd/config.json").read_text())
    assert ("flatpak" in config["modules"]) == nightly
    assert ("brew" in config["modules"]) == nightly
    if not nightly:
        for relative, content in baseline.items():
            if (destination / relative).exists():
                assert (destination / relative).read_bytes() == content
        return

    screens = yaml.safe_load(catalog.read_text())["screens"]
    actions = [action["id"] for screen in screens for action in screen["actions"]]
    assert len(actions) == len(set(actions))
    for action in ("default-deck-session", "configure-opengamepadui", "htpc-auto-hdr",
                   "inputplumber", "steamos-automount"):
        assert (action in actions) == deck
    for action in ("global-dlss", "update-nvidia-runtime"):
        assert (action in actions) == nvidia
    assert "update-bazzite" in actions
    for image in ("shared", desktop):
        for overlay in (PORTAL / image).rglob("*"):
            if overlay.is_file() and overlay.name != "tools.yml":
                assert (destination / overlay.relative_to(PORTAL / image)).read_bytes() == overlay.read_bytes()
    if nvidia:
        notify = destination / "usr/libexec/ublue-nvidia-flatpak-runtime-notify"
        assert notify.read_bytes() == (PORTAL / "nvidia" / notify.relative_to(destination)).read_bytes()


@pytest.mark.parametrize("branch", ["main", "stable", "testing", "unstable", "custom"])
def test_portal_package_selection(branch):
    script = (ROOT / "build_files/bazzite/07-install-packages.sh").read_text()
    script = script.split("# -- Replace switcheroo-control", 1)[0]
    result = subprocess.run(
        ["bash", "-c", 'dnf5() { printf "%s\\n" "$@"; }\n' + script],
        env=dict(os.environ, IMAGE_BRANCH=branch), check=True,
        capture_output=True, text=True,
    )
    packages = result.stdout.splitlines()
    nightly = branch in ("testing", "unstable")
    assert ("bazzite-portal-nightly" in packages) == nightly
    assert ("bazzite-portal" in packages) != nightly
    assert "bazzite-updater" in packages


def test_portal_preserves_current_actions():
    legacy = yaml.safe_load((SYSTEM_FILES / "desktop/shared/usr/share/yafti/yafti.yml").read_text())
    shared = (PORTAL / "shared/usr/share/bazzite-portal/tools.yml").read_text()
    combined = shared
    for variant in ("deck", "nvidia"):
        combined += "\n" + (SYSTEM_FILES / variant / "portal-tools" / f"tools-{variant}.yml").read_text()
    actions = {
        action["id"]: action
        for screen in yaml.safe_load(combined)["screens"]
        for action in screen["actions"]
    }
    native_actions = {"get-logs", "rollback-bazzite", "fix-reset-steam"}
    for screen in legacy["screens"]:
        if screen["title"] == "Welcome!":
            continue
        for action in screen["actions"]:
            if action["id"] in native_actions:
                continue
            migrated = dict(actions[action["id"]])
            if action["id"] == "default-deck-session":
                migrated["status_script"] += "\n"
            assert migrated == action


@pytest.mark.parametrize("pinned", [False, True])
@pytest.mark.parametrize("legacy_autostart", [False, True])
def test_portal_migrates_existing_gnome_preferences(tmp_path, pinned, legacy_autostart):
    autostart = tmp_path / "autostart/bazzite-portal.desktop"
    autostart.parent.mkdir()
    content = "yafti_gtk.py /usr/share/yafti/yafti.yml" if legacy_autostart else "custom-portal"
    autostart.write_text(content)
    pins = "['steam.desktop', 'io.github.ublue_os.yafti_gtk.desktop']" if pinned else "['steam.desktop']"
    script = (PORTAL / "shared/usr/libexec/bazzite-portal-migrate").read_text()
    result = subprocess.run(
        ["bash", "-c", """
gsettings() {
    if [[ $1 == get ]]; then
        printf '%s\\n' "$PINS"
    else
        printf '%s\\n' "$4"
    fi
}
set -- silverblue
""" + script],
        env=dict(os.environ, XDG_CONFIG_HOME=str(tmp_path), PINS=pins),
        check=True, capture_output=True, text=True,
    )
    assert autostart.exists() != legacy_autostart
    if not legacy_autostart:
        assert autostart.read_text() == content
    assert result.stdout.strip() == (
        pins.replace("io.github.ublue_os.yafti_gtk.desktop", "io.github.Xarishark.bazzite_portal.desktop")
        if pinned else ""
    )
