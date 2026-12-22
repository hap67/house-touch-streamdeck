#!/usr/bin/env python3
"""sign-stream-deck.sh with stand-ins for the certificate and Apple's notary: nothing is signed with a real certificate,
nothing is sent, and no keychain is opened. The real codesign signs ad hoc where the script asks for the stand-in's name.

    TO_SIGN="…/build/Stream Deck/To Sign" python3 StreamDeck/Signing/test_signing.py      (else it builds one first)
"""
import datetime
import os
import shutil
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
PLUGIN = "com.5th-imperium.indigohome.streamdeck"
NAME = "Developer ID Application: Made Up (ABCDE12345)"
SCRATCH = tempfile.mkdtemp(prefix="house-touch-signing-")
GIVEN = os.environ.get("TO_SIGN")

TOOLS = {
    "security": """case "$1" in
find-identity) [ -z "$STAND_IN_IDENTITIES" ] || printf "$STAND_IN_IDENTITIES" ;;
find-certificate) /usr/bin/openssl x509 -in "$STAND_IN_FOLDER/cert$STAND_IN_DAYS.pem" ;; esac""",
    # Ad hoc, without the parts that need a certificate; what it says about them is the stand-in's.
    "codesign": """echo "codesign $*" >> "$STAND_IN_LOG"
case "$*" in
*"--timestamp --sign"*) [ -z "$STAND_IN_NO_SIGN" ] || { echo "The timestamp service is not available." >&2; exit 1; }
  for last; do :; done; exec /usr/bin/codesign --force --options runtime --sign - "$last" ;;
*--display*) printf "flags=0x10000(runtime)\\n" >&2; [ -n "$STAND_IN_NO_TIME" ] || echo "Timestamp=today" >&2
  [ -n "$STAND_IN_OTHER" ] || echo "Authority=Developer ID Application: Made Up (ABCDE12345)" >&2 ;;
*) exec /usr/bin/codesign "$@" ;; esac""",
    "spctl": """[ -n "$STAND_IN_REFUSED" ] && { echo "rejected" >&2; exit 3; }; echo "accepted source=Notarized Developer ID" >&2""",
    "xcrun": """echo "xcrun $*" >> "$STAND_IN_LOG"
case "$*" in
"--find notarytool") echo "$STAND_IN_FOLDER/tools/notarytool" ;;
"--find stapler") echo "$STAND_IN_FOLDER/tools/stapler" ;;
"notarytool history"*) case "$*" in *"--keychain-profile saved"*|*"made up.p8 --key-id K1 --issuer I1"*) ;; *) exit 69 ;; esac ;;
"notarytool submit"*) printf '{"id":"11-22","status":"%s"}' "${STAND_IN_ANSWER:-Accepted}" ;;
"notarytool log"*) echo "the binary is not signed" ;; esac""",
    "stapler": """echo "stapler $*" >> "$STAND_IN_LOG\"""",
    "notarytool": "exit 1",
}


def setUpModule():
    global GIVEN
    if not GIVEN:
        subprocess.run([os.path.join(ROOT, "scripts/build-stream-deck.sh")], env=dict(os.environ, OUTPUT=os.path.join(SCRATCH, "built"), ARCHS="arm64"),
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        GIVEN = os.path.join(SCRATCH, "built", "To Sign")
    os.mkdir(os.path.join(SCRATCH, "tools"))
    for name, text in TOOLS.items():
        path = os.path.join(SCRATCH, "tools", name)
        with open(path, "w") as file:
            file.write("#!/bin/sh\n" + text + "\n")
        os.chmod(path, 0o755)
    for days in (49, 12):
        subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", str(days), "-subj", "/CN=Made Up", "-keyout", os.path.join(SCRATCH, "key.pem"),
                        "-out", os.path.join(SCRATCH, f"cert{days}.pem")], check=True, capture_output=True)


def tearDownModule():
    shutil.rmtree(SCRATCH)


class Signing(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.mkdtemp(dir=SCRATCH)
        self.given = os.path.join(self.folder, "To Sign")
        shutil.copytree(GIVEN, self.given, symlinks=True)
        shutil.copy(os.path.join(HERE, "sign-stream-deck.sh"), self.given)
        self.log = os.path.join(self.folder, "log")
        self.app = os.path.join(self.given, PLUGIN + ".sdPlugin", "HouseTouch.app")
        self.result = os.path.join(self.given, "House Touch.streamDeckPlugin")

    def run_it(self, *arguments, **more):
        environment = dict({"PATH": os.path.join(SCRATCH, "tools") + ":/usr/bin:/bin:/usr/sbin", "HOME": self.folder, "STAND_IN_FOLDER": SCRATCH, "STAND_IN_LOG": self.log,
                            "STAND_IN_DAYS": "49", "STAND_IN_IDENTITIES": f'  1) ABC "{NAME}"\\n  2) DEF "Apple Development: Made Up (X)"\\n'}, **more)
        done = subprocess.run([os.path.join(self.given, "sign-stream-deck.sh"), *arguments], env=environment, capture_output=True, text=True, cwd="/")
        return done.returncode, done.stdout + done.stderr

    def refused(self, word, *arguments, **more):
        code, words = self.run_it(*(arguments or ("--notary-profile", "saved")), **more)
        self.assertNotEqual(code, 0, words)
        self.assertIn(word, words)
        self.assertFalse(os.path.exists(self.result), "nothing to install is left behind")
        return words

    def done(self):
        if not os.path.exists(self.log):
            return ""
        with open(self.log) as file:
            return file.read()

    def test_signs_notarizes_and_packs(self):
        code, words = self.run_it("--notary-profile", "saved")
        self.assertEqual(code, 0, words)
        self.assertNotIn("WARNING", words)
        self.assertIn("in 48 days" if "in 48 days" in words else "in 49 days", words)
        self.assertIn(f"--options runtime --timestamp --sign {NAME}", self.done())
        self.assertIn("stapler staple", self.done())
        with tempfile.TemporaryDirectory(dir=SCRATCH) as out:
            subprocess.run(["ditto", "-x", "-k", self.result, out], check=True)
            self.assertEqual(os.listdir(out), [PLUGIN + ".sdPlugin"])
            subprocess.run(["/usr/bin/codesign", "--verify", "--strict", os.path.join(out, PLUGIN + ".sdPlugin", "HouseTouch.app")], check=True)
        # Again, from the same folder.
        self.assertEqual(self.run_it("--notary-profile", "saved")[0], 0)

    def test_signing_on_one_mac_and_finishing_on_another(self):
        self.assertIn("two steps", self.refused("two steps", "--sign-only", "--finish", self.log_file("any.zip")))
        code, words = self.run_it("--sign-only")
        self.assertEqual(code, 0, words)
        self.assertIn("isn't notarized yet", words)
        self.assertNotIn("notarytool", self.done(), "the Mac with the certificate needs no login")
        self.assertFalse(os.path.exists(self.result), "nothing that looks ready to install")
        signed = os.path.join(self.folder, "elsewhere, signed.zip")
        shutil.move(os.path.join(self.given, "House Touch signed.zip"), signed)
        login = ("--notary-key", self.log_file("made up.p8"), "--notary-key-id", "K1", "--notary-issuer", "I1")
        self.refused("no notary login", "--finish", signed)
        self.refused("--notary-issuer", "--finish", signed, *login[:4])
        self.refused("doesn't work", "--finish", signed, *login[:5], "I2")
        self.refused("there is no file", "--finish", signed + "x", *login)
        self.refused("isn't signed with a Developer ID", "--finish", signed, *login, STAND_IN_OTHER="1")
        self.assertNotIn("submit", self.done())
        # The Mac that finishes has no certificate.
        code, words = self.run_it("--finish", signed, *login, STAND_IN_IDENTITIES="")
        self.assertEqual(code, 0, words)
        self.assertIn("stapler staple", self.done())
        with tempfile.TemporaryDirectory(dir=SCRATCH) as out:
            subprocess.run(["ditto", "-x", "-k", self.result, out], check=True)
            subprocess.run(["/usr/bin/codesign", "--verify", "--strict", os.path.join(out, PLUGIN + ".sdPlugin", "HouseTouch.app")], check=True)
        os.remove(self.result)
        # Something changed on the way, or it is of another build.
        for name, word in (("panel/panel.js", "isn't of this build"), ("extra.js", "other files")):
            with tempfile.TemporaryDirectory(dir=SCRATCH) as out:
                subprocess.run(["ditto", "-x", "-k", signed, out], check=True)
                with open(os.path.join(out, PLUGIN + ".sdPlugin", name), "a") as file:
                    file.write("// changed\n")
                bad = os.path.join(self.folder, "bad.zip")
                subprocess.run(["ditto", "-c", "-k", "--keepParent", os.path.join(out, PLUGIN + ".sdPlugin"), bad], check=True)
            self.refused(word, "--finish", bad, *login)

    def log_file(self, name):
        path = os.path.join(self.folder, name)
        open(path, "a").close()
        return path

    def test_only_looking_signs_nothing(self):
        code, words = self.run_it("--check", "--notary-profile", "saved")
        self.assertEqual(code, 0, words)
        self.assertFalse(os.path.exists(self.result))
        self.assertNotIn("--timestamp", self.done())
        self.assertNotIn("submit", self.done())

    def test_checks_what_it_was_given(self):
        panel = os.path.join(self.given, PLUGIN + ".sdPlugin", "panel", "panel.js")
        with open(panel, "a") as file:
            file.write("// changed\n")
        self.refused("isn't as it was built")
        shutil.copy(os.path.join(GIVEN, PLUGIN + ".sdPlugin", "panel", "panel.js"), panel)
        extra = os.path.join(self.given, PLUGIN + ".sdPlugin", "extra.js")
        open(extra, "w").close()
        self.assertIn("extra.js", self.refused("weren't built"))
        os.remove(extra)
        program = os.path.join(self.app, "Contents", "MacOS", "HouseTouchStreamDeck")
        os.chmod(program, 0o644)
        self.refused("executable")
        os.chmod(program, 0o755)
        with open(os.path.join(self.given, "version.txt"), "w") as file:
            file.write("9.9.9.9\n")
        self.refused("versions differ")
        os.remove(os.path.join(self.given, "checksums.txt"))
        self.refused("checksums.txt")
        shutil.rmtree(os.path.dirname(self.app))
        self.refused("To Sign")
        self.assertEqual(self.done(), "", "nothing was tried")

    def test_a_copy_for_tests_is_turned_down(self):
        plist = os.path.join(self.app, "Contents", "Info.plist")
        subprocess.run(["plutil", "-replace", "CFBundleIdentifier", "-string", PLUGIN + ".test", plist], check=True)
        subprocess.run(f'find "{PLUGIN}.sdPlugin" -type f -print0 | sort -z | xargs -0 shasum -a 256 > checksums.txt', shell=True, cwd=self.given, check=True)
        self.refused("a copy for tests")

    def test_says_what_is_missing(self):
        self.refused("no valid \"Developer ID Application\"", STAND_IN_IDENTITIES='  1) DEF "Apple Development: Made Up (X)"\\n')
        self.refused("more than one", STAND_IN_IDENTITIES=f'  1) ABC "{NAME}"\\n  2) DEF "Developer ID Application: Other (Y)"\\n')
        self.refused("no valid certificate", "--identity", "Developer ID Application: Nobody", "--notary-profile", "saved")
        self.refused("no notary login", "--identity", NAME)
        self.refused("doesn't work", "--notary-profile", "unknown")

    def test_warns_before_the_certificate_ends(self):
        code, words = self.run_it("--check", "--notary-profile", "saved", STAND_IN_DAYS="12")
        self.assertEqual(code, 0, words)
        self.assertIn("WARNING: fewer than 30 days", words)

    def test_stops_when_apple_or_macos_says_no(self):
        self.refused("didn't sign", STAND_IN_NO_SIGN="1")
        self.refused("no secure timestamp", STAND_IN_NO_TIME="1")
        self.assertIn("the binary is not signed", self.refused("didn't accept it (Invalid)", STAND_IN_ANSWER="Invalid"))
        self.refused("wouldn't open it", STAND_IN_REFUSED="1")


if __name__ == "__main__":
    unittest.main(verbosity=2)
