"""Tests for site/install.sh. Run: python3 -I scripts/release/test_install.py

Each test serves a local appcast and zip through file:// URLs and installs into a temporary folder
(WORKDECK_INSTALL_DIR), so the real Workdeck is never quit, replaced or opened.
"""

import os
import pathlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "site" / "install.sh"
TEAM_REQUIREMENT = 'anchor apple generic and certificate leaf[subject.OU] = "J55BY69CVU"'
LOCAL_BUILD = ROOT / "build" / "Build" / "Products" / "Release" / "Workdeck.app"


def team_app():
    """The local Release build when it is signed by Workdeck's team (only on the author's Mac)."""
    if not LOCAL_BUILD.exists():
        return None
    check = subprocess.run(["codesign", "--verify", "--deep", "--strict", f"-R={TEAM_REQUIREMENT}", str(LOCAL_BUILD)],
                           capture_output=True)
    return LOCAL_BUILD if check.returncode == 0 else None


def make_app(directory):
    """A minimal app bundle, ad-hoc signed."""
    app = pathlib.Path(directory) / "Workdeck.app"
    (app / "Contents" / "MacOS").mkdir(parents=True)
    (app / "Contents" / "Info.plist").write_text(
        '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>'
        "<key>CFBundleIdentifier</key><string>com.appcreators.workdeck</string>"
        "<key>CFBundleExecutable</key><string>Workdeck</string></dict></plist>")
    shutil.copy("/usr/bin/true", app / "Contents" / "MacOS" / "Workdeck")
    subprocess.run(["codesign", "-f", "-s", "-", str(app)], check=True, capture_output=True)
    return app


def make_appcast(directory, zip_url, version="9.9.9", min_system="26.0", build="99"):
    enclosure = f'<enclosure url="{zip_url}" length="1" type="application/octet-stream" sparkle:edSignature="x" />' if zip_url else ""
    path = pathlib.Path(directory) / "appcast.xml"
    path.write_text(f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel><title>Workdeck</title>
    <item>
      <title>Version {version}</title>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{min_system}</sparkle:minimumSystemVersion>
      {enclosure}
    </item>
  </channel>
</rss>
""")
    return path


class InstallTests(unittest.TestCase):
    def setUp(self):
        self.tmp_holder = tempfile.TemporaryDirectory()
        self.tmp = pathlib.Path(self.tmp_holder.name)
        self.install_dir = self.tmp / "Applications"
        self.install_dir.mkdir()
        self.served = self.tmp / "served"
        self.served.mkdir()

    def tearDown(self):
        self.tmp_holder.cleanup()

    def run_script(self, app=None, version="9.9.9", appcast_url=None, with_enclosure=True, min_system="26.0", bin_dir=None, path="/usr/bin:/bin:/usr/sbin:/sbin", home=None, build="99", args=()):
        if appcast_url is None:
            zip_url = None
            if with_enclosure and app is not None:
                zip_path = self.served / f"Workdeck-{version}.zip"
                subprocess.run(["ditto", "-c", "-k", "--keepParent", str(app), str(zip_path)], check=True)
                zip_url = zip_path.as_uri()
            appcast_url = make_appcast(self.served, zip_url, version, min_system, build).as_uri()
        env = dict(os.environ, WORKDECK_APPCAST_URL=appcast_url, WORKDECK_INSTALL_DIR=str(self.install_dir),
                   WORKDECK_BIN_DIR=str(bin_dir or self.tmp / "bin"), PATH=path)
        if home is not None:
            env["HOME"] = str(home)
        return subprocess.run(["/bin/bash", str(SCRIPT), *args], capture_output=True, text=True, env=env, timeout=120)

    def test_script_body_runs_only_from_main(self):
        lines = [line for line in SCRIPT.read_text().splitlines() if line.strip()]
        self.assertEqual(lines[-1].strip(), 'main "$@"')

    def test_unsigned_download_is_refused(self):
        result = self.run_script(app=make_app(self.tmp / "build"))
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("Error: The download is not signed by Workdeck's team; nothing was installed.", result.stderr)
        self.assertFalse((self.install_dir / "Workdeck.app").exists())

    def test_appcast_without_download_is_refused(self):
        result = self.run_script(app=make_app(self.tmp / "build"), with_enclosure=False)
        self.assertEqual(result.returncode, 1)
        self.assertIn("Error: The release information has no download.", result.stderr)
        self.assertFalse((self.install_dir / "Workdeck.app").exists())

    def test_unreachable_appcast_is_reported(self):
        result = self.run_script(appcast_url=(self.tmp / "missing.xml").as_uri())
        self.assertEqual(result.returncode, 1)
        self.assertIn("Error: Could not download the release information. Check the connection and try again.",
                      result.stderr)

    @unittest.skipUnless(team_app(), "no build signed by team J55BY69CVU on this Mac")
    def test_team_signed_release_installs(self):
        result = self.run_script(app=team_app())
        self.assertEqual(result.returncode, 0, result.stderr)
        bin_dir = self.tmp / "bin"
        self.assertEqual(result.stdout.splitlines(), [
            "==> Downloading Workdeck 9.9.9…",
            "==> Checking the signature (team J55BY69CVU)…",
            f"==> Installing to {self.install_dir}/Workdeck.app…",
            f"==> Linked the workdeck command: {bin_dir}/workdeck",
            f"    {bin_dir} is not on your PATH. Add this line to ~/.zshrc:",
            f'      export PATH="{bin_dir}:$PATH"',
            "==> Chats you start from workdeck keep running after SSH disconnects",
            "    only with tmux. Install it with: brew install tmux",
            "Workdeck 9.9.9 is installed.",
            "Next: click the Workdeck icon in the menu bar → gear → Settings → Connect.",
            "Updates install themselves from now on.",
        ])
        self.assertTrue((self.install_dir / "Workdeck.app" / "Contents" / "Info.plist").exists())

    @unittest.skipUnless(team_app(), "no build signed by team J55BY69CVU on this Mac")
    def test_install_links_the_command(self):
        result = self.run_script(app=team_app())
        self.assertEqual(result.returncode, 0, result.stderr)
        link = self.tmp / "bin" / "workdeck"
        self.assertTrue(link.is_symlink())
        self.assertEqual(os.readlink(link), str(self.install_dir / "Workdeck.app" / "Contents" / "Helpers" / "workdeck"))
        self.assertIn(f"==> Linked the workdeck command: {link}", result.stdout)

    @unittest.skipUnless(team_app(), "no build signed by team J55BY69CVU on this Mac")
    def test_install_keeps_a_file_it_did_not_link(self):
        link = self.tmp / "bin" / "workdeck"
        link.parent.mkdir()
        link.write_bytes(b"mine\n")
        result = self.run_script(app=team_app())
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(link.read_bytes(), b"mine\n")
        self.assertFalse(link.is_symlink())
        self.assertIn(f"Warning: {link} exists and is not Workdeck's; left as it is.", result.stderr)

    @unittest.skipUnless(team_app(), "no build signed by team J55BY69CVU on this Mac")
    def test_path_hint_when_bin_dir_is_not_on_path(self):
        hint = [f"    {self.tmp / 'bin'} is not on your PATH. Add this line to ~/.zshrc:",
                f'      export PATH="{self.tmp / "bin"}:$PATH"']
        result = self.run_script(app=team_app())
        for line in hint:
            self.assertIn(line, result.stdout.splitlines())
        result = self.run_script(app=team_app(), path=f"{self.tmp / 'bin'}:/usr/bin:/bin:/usr/sbin:/sbin")
        for line in hint:
            self.assertNotIn(line, result.stdout.splitlines())

    @unittest.skipUnless(team_app(), "no build signed by team J55BY69CVU on this Mac")
    def test_path_hint_uses_home_when_bin_dir_is_under_it(self):
        home = self.tmp / "home"
        home.mkdir()
        result = self.run_script(app=team_app(), home=home, bin_dir=home / ".local" / "bin")
        lines = result.stdout.splitlines()
        self.assertIn("    ~/.local/bin is not on your PATH. Add this line to ~/.zshrc:", lines)
        self.assertIn('      export PATH="$HOME/.local/bin:$PATH"', lines)

    @unittest.skipUnless(team_app(), "no build signed by team J55BY69CVU on this Mac")
    def test_tmux_hint_when_tmux_is_missing(self):
        hint = ["==> Chats you start from workdeck keep running after SSH disconnects",
                "    only with tmux. Install it with: brew install tmux"]
        result = self.run_script(app=team_app())
        for line in hint:
            self.assertIn(line, result.stdout.splitlines())
        fake = self.tmp / "fakebin"
        fake.mkdir()
        (fake / "tmux").write_text("#!/bin/sh\n")
        (fake / "tmux").chmod(0o755)
        result = self.run_script(app=team_app(), path=f"{fake}:/usr/bin:/bin:/usr/sbin:/sbin")
        for line in hint:
            self.assertNotIn(line, result.stdout.splitlines())

    @unittest.skipUnless(team_app(), "no build signed by team J55BY69CVU on this Mac")
    def test_install_replaces_an_existing_app(self):
        old = self.install_dir / "Workdeck.app"
        (old / "Contents").mkdir(parents=True)
        (old / "Contents" / "old-marker").write_text("old")
        result = self.run_script(app=team_app())
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((old / "Contents" / "old-marker").exists())
        self.assertTrue((old / "Contents" / "Info.plist").exists())
        self.assertFalse((self.install_dir / ".Workdeck.app.new").exists())


    @unittest.skipUnless(team_app(), "no build signed by team J55BY69CVU on this Mac")
    def test_unwritable_install_dir_changes_nothing(self):
        old = self.install_dir / "Workdeck.app"
        (old / "Contents").mkdir(parents=True)
        (old / "Contents" / "old-marker").write_text("old")
        self.install_dir.chmod(0o555)
        try:
            result = self.run_script(app=team_app())
        finally:
            self.install_dir.chmod(0o755)
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"Error: Cannot write to {self.install_dir}.", result.stderr)
        self.assertTrue((old / "Contents" / "old-marker").exists())
        self.assertFalse((self.install_dir / ".Workdeck.app.new").exists())
        self.assertNotIn("==> Installing", result.stdout)

    @unittest.skipUnless(team_app(), "no build signed by team J55BY69CVU on this Mac")
    def test_an_old_app_that_cannot_be_deleted_is_set_aside(self):
        # A folder in the old bundle whose files cannot be removed (another admin's bundle): the new app still goes
        # in whole, and the old copy is only reported, never left half deleted in place.
        old = self.install_dir / "Workdeck.app"
        locked = old / "Contents" / "Locked"
        locked.mkdir(parents=True)
        (locked / "file").write_text("x")
        locked.chmod(0o555)
        try:
            result = self.run_script(app=team_app())
        finally:
            for path in self.install_dir.rglob("Locked"):
                path.chmod(0o755)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((old / "Contents" / "Info.plist").exists())
        self.assertFalse((old / "Contents" / "Locked").exists())
        self.assertFalse((self.install_dir / ".Workdeck.app.new").exists())
        self.assertIn("Warning: Could not remove the previous version", result.stderr)
        self.assertNotIn("rm:", result.stderr)

    def test_a_release_for_a_newer_macos_is_refused_before_downloading(self):
        this_mac = subprocess.run(["sw_vers", "-productVersion"], capture_output=True, text=True).stdout.strip()
        result = self.run_script(app=make_app(self.tmp / "build"), min_system="99.0")
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"Error: Workdeck 9.9.9 needs macOS 99.0 or later (this Mac has {this_mac}).", result.stderr)
        self.assertNotIn("==> Downloading", result.stdout)

    def test_check_prints_the_newest_version_and_build(self):
        result = self.run_script(app=make_app(self.tmp / "build"), version="1.9.0", build="142", args=["--check"])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "1.9.0 142\n")
        self.assertEqual(result.stderr, "")

    def test_check_refuses_a_release_for_a_newer_macos(self):
        this_mac = subprocess.run(["sw_vers", "-productVersion"], capture_output=True, text=True).stdout.strip()
        result = self.run_script(app=make_app(self.tmp / "build"), min_system="99.0", args=["--check"])
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.stderr, f"Error: Workdeck 9.9.9 needs macOS 99.0 or later (this Mac has {this_mac}).\n")

    def test_check_changes_nothing(self):
        # The zip is not there: a download would fail the check. An app already in place stays as it is.
        old = self.install_dir / "Workdeck.app"
        (old / "Contents").mkdir(parents=True)
        (old / "Contents" / "old-marker").write_text("old")
        appcast = make_appcast(self.served, (self.served / "missing.zip").as_uri())
        result = self.run_script(appcast_url=appcast.as_uri(), args=["--check"])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "9.9.9 99\n")
        self.assertEqual(sorted(path.name for path in self.install_dir.iterdir()), ["Workdeck.app"])
        self.assertEqual([path.name for path in (old / "Contents").iterdir()], ["old-marker"])
        self.assertFalse((self.tmp / "bin").exists())

    def test_check_tells_a_feed_it_cannot_read_apart(self):
        # 2, not the 1 of a release that does not fit: the command words the two differently.
        result = self.run_script(appcast_url=(self.tmp / "missing.xml").as_uri(), args=["--check"])
        self.assertEqual(result.returncode, 2)
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.stderr,
                         "Error: Could not download the release information. Check the connection and try again.\n")
        result = self.run_script(app=make_app(self.tmp / "build"), with_enclosure=False, args=["--check"])
        self.assertEqual(result.returncode, 2)
        self.assertEqual(result.stderr, "Error: The release information has no download.\n")

    def test_an_unknown_option_installs_nothing(self):
        result = self.run_script(app=make_app(self.tmp / "build"), args=["--chek"])
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stderr, 'Error: Unknown option "--chek".\n')
        self.assertEqual(result.stdout, "")

    @unittest.skipUnless(team_app(), "no build signed by team J55BY69CVU on this Mac")
    def test_an_update_ends_without_first_install_lines(self):
        old = self.install_dir / "Workdeck.app"
        (old / "Contents").mkdir(parents=True)
        (old / "Contents" / "old-marker").write_text("old")
        result = self.run_script(app=team_app())
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = result.stdout.splitlines()
        self.assertEqual(lines[-1], "Workdeck 9.9.9 is installed.")
        self.assertNotIn("Next: click the Workdeck icon in the menu bar → gear → Settings → Connect.", lines)
        self.assertNotIn("Updates install themselves from now on.", lines)

    @unittest.skipUnless(team_app(), "no build signed by team J55BY69CVU on this Mac")
    def test_a_first_install_keeps_its_next_steps(self):
        result = self.run_script(app=team_app())
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines()[-3:], [
            "Workdeck 9.9.9 is installed.",
            "Next: click the Workdeck icon in the menu bar → gear → Settings → Connect.",
            "Updates install themselves from now on.",
        ])

    def test_script_parses(self):
        self.assertEqual(subprocess.run(["/bin/bash", "-n", str(SCRIPT)]).returncode, 0)

    def test_the_app_is_opened_with_a_clean_environment(self):
        """An app opened from a shell gets that shell's variables, and Workdeck hands its environment on to the chats in
        its tmux: what the script opens gets HOME, USER, LOGNAME and the system PATH only."""
        text = SCRIPT.read_text()
        start = text.index("clean_env() {")
        function = text[start:text.index("\n}\n", start) + 3]
        env = dict(os.environ, GIT_EDITOR="true", CLAUDECODE="1", MAKEFLAGS="-j", TERM_PROGRAM="Apple_Terminal",
                   PATH="/opt/agent/bin:/usr/bin:/bin")
        result = subprocess.run(["/bin/bash", "-c", f"set -euo pipefail\n{function}\nclean_env /usr/bin/env"],
                                capture_output=True, text=True, env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        user = subprocess.run(["/usr/bin/id", "-un"], capture_output=True, text=True).stdout.strip()
        variables = dict(line.split("=", 1) for line in result.stdout.splitlines())
        self.assertEqual(variables, {"HOME": os.environ["HOME"], "USER": user, "LOGNAME": user,
                                     "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"})
        # Every opening of the app goes through it, and so does make install's.
        opens = [line.strip() for line in text.splitlines() if "open " in line and "Workdeck.app" in line]
        self.assertTrue(opens)
        self.assertTrue(all(line.startswith("clean_env /usr/bin/open ") for line in opens), opens)
        makefile = (ROOT / "Makefile").read_text()
        make_opens = [line.strip() for line in makefile.splitlines() if "open " in line and "Workdeck.app" in line]
        self.assertEqual(len(make_opens), 1, make_opens)
        self.assertTrue(make_opens[0].startswith("/usr/bin/env -i HOME=\"$$HOME\" USER=\"$$(/usr/bin/id -un)\" "
                                                 "LOGNAME=\"$$(/usr/bin/id -un)\" PATH=/usr/bin:/bin:/usr/sbin:/sbin "
                                                 "/usr/bin/open "), make_opens)


class PageTests(unittest.TestCase):
    def test_page_and_readme_share_the_command(self):
        command = "curl -fsSL https://luckywins.github.io/Workdeck/install.sh | bash"
        self.assertIn(command, (ROOT / "site" / "index.html").read_text())
        self.assertIn(command, (ROOT / "README.md").read_text())

    def test_animations_have_a_still_for_reduced_motion(self):
        page = (ROOT / "site" / "index.html").read_text()
        for still, animated in [
            ("notch-expanded", "notch-hover-animated"), ("alert-session", "alert-session-animated"),
            ("chats-dark", "switch-account-animated"), ("closed-lid", "closed-lid-animated"),
            ("notes-capture", "notes-capture-animated"), ("instances-dark", "instances-animated"),
            ("cli-home", "cli-terminal-animated"),
        ]:
            source = f'<source media="(prefers-reduced-motion: reduce)" srcset="screenshots/{still}.png">'
            # The still loads with the page; the script swaps in the animation once the page has loaded.
            image = f'src="screenshots/{still}.png" data-animated="screenshots/{animated}.png"'
            self.assertIn(source, page)
            self.assertIn(image, page)
            self.assertLess(page.index(source), page.index(image))
        self.assertIn("img[data-animated]", page)

    def test_every_tour_image_exists(self):
        page = (ROOT / "site" / "index.html").read_text()
        import re
        for name in set(re.findall(r'screenshots/([a-z0-9-]+\.png)', page)):
            self.assertTrue((ROOT / "docs" / "media" / "screenshots" / name).exists(), name)

    def test_animations_load_with_their_tab_not_all_at_once(self):
        page = (ROOT / "site" / "index.html").read_text()
        # Seven animations are about 20 MB: each is fetched when its tab (or the one before it) shows.
        self.assertNotIn("document.querySelectorAll('img[data-animated]').forEach", page)
        self.assertIn("window.tourAnimations.prepare(slides[i])", page)
        self.assertIn("window.tourAnimations.prepare(slides[(i + 1) % slides.length])", page)

    def test_narrow_blocks_show_the_whole_window_scene(self):
        page = (ROOT / "site" / "index.html").read_text()
        # Taller than wide, cover would crop the scene's sides (the chooser, the Terminal): contain instead.
        self.assertIn("@container (max-aspect-ratio: 1 / 1) { .slide.bleed > picture img { object-fit: contain; } }", page)
        self.assertIn("@container (max-aspect-ratio: 540 / 513) { .week { width: 100cqw; } }", page)

    def test_the_week_stills_match_the_page_numbers(self):
        # The .week CSS has these sizes written in (WeekScene's printout); a new render must keep them.
        def size(name):
            data = (ROOT / "docs" / "media" / "screenshots" / name).read_bytes()
            return int.from_bytes(data[16:20], "big"), int.from_bytes(data[20:24], "big")
        self.assertEqual(size("week-frame.png"), (1080, 1026))
        self.assertEqual(size("week-body.png"), (920, 1736))
        self.assertEqual(size("week-grid-empty.png"), (810, 204))

    def test_the_week_scene_stops_moving_for_reduced_motion(self):
        page = (ROOT / "site" / "index.html").read_text()
        self.assertIn("@media (prefers-reduced-motion: reduce) { .week.playing .grid, .week.playing .content { animation: none; } }", page)

    def test_readme_no_longer_sends_people_to_the_zip(self):
        readme = (ROOT / "README.md").read_text()
        self.assertNotIn("com.apple.quarantine", readme)
        self.assertNotIn("Workdeck-x.y.z.zip", readme)


if __name__ == "__main__":
    unittest.main()
