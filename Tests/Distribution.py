"""Exercise the TestFlight command with no signing tools or accounts on PATH."""
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile


def mock_tool(tool, args):
    def record(event):
        with open("events", "a") as log:
            print(event, file=log)

    def option(flag):
        return args[args.index(flag) + 1]

    failure = os.environ.get("FAIL_AT")
    if tool == "codesign":
        assert "--strict" in args
        record("verify")
        return int(failure == "signature")

    assert tool == "xcodebuild"
    archive = Path(option("-archivePath"))
    assert archive.parent.parent == Path.cwd() / ".build"
    if args[0] == "-exportArchive":
        assert "-allowProvisioningUpdates" in args
        options = plistlib.loads(Path(option("-exportOptionsPlist")).read_bytes())
        assert options == dict(teamID="ABCD123456", method="app-store-connect", destination="upload",
                               testFlightInternalTestingOnly=True, signingStyle="automatic",
                               manageAppVersionAndBuildNumber=False)
        record("internal")
        return int(failure == "upload")

    assert args[-1] == "archive"
    record("archive")
    signed = "-allowProvisioningUpdates" in args
    if signed:
        assert {"DEVELOPMENT_TEAM=ABCD123456", "AEQ_MOBILE_BUNDLE_ID=org.example.AEQ",
                "CURRENT_PROJECT_VERSION=42"}.issubset(args)
    else:
        assert "CODE_SIGNING_ALLOWED=NO" in args
    # Reuse the device executables and artwork. Only the fixture plists change.
    source = Path(os.environ["FIXTURE"])
    app = archive / "Products/Applications/AEQPocket.app"
    for suffix in [".", "PlugIns/AEQLive.appex"]:
        bundle = app / suffix
        bundle.mkdir(parents=True)
        info = plistlib.loads((source / suffix / "Info.plist").read_bytes())
        if signed:
            info["CFBundleIdentifier"] = "org.example.AEQ" + (".live" if suffix != "." else "")
            info["CFBundleVersion"] = "41" if failure == "build" else "42"
        if failure == "extension" and suffix != ".":
            info["CFBundleIdentifier"] = "org.example.other"
        (bundle / "Info.plist").write_bytes(plistlib.dumps(info))
        executable = info["CFBundleExecutable"]
        (bundle / executable).symlink_to(source / suffix / executable)
    for name in ["Assets.car", "PrivacyInfo.xcprivacy"]:
        (app / name).symlink_to(source / name)
    return 0


def check(work, fixture):
    script = work / "Tools/archive-mobile.sh"
    script.parent.mkdir()
    shutil.copyfile("Tools/archive-mobile.sh", script)
    commands = work / "commands"
    commands.mkdir()
    for name in ["dirname", "mkdir", "mktemp", "plutil", "lipo", "grep"]:
        (commands / name).symlink_to(shutil.which(name))
    for name in ["xcodebuild", "codesign"]:
        mock = commands / name
        mock.write_text('#!/bin/bash\nexec "$PYTHON" -I "$TEST" --mock ' + name + ' "$@"\n')
        mock.chmod(0o700)
    env = dict(PATH=str(commands), PYTHON=sys.executable, TEST=str(Path(__file__).resolve()),
               FIXTURE=str(fixture))
    events = work / "events"

    def run(args, expected, code=0, failure=""):
        events.write_text("")
        result = subprocess.run(["/bin/bash", "--noprofile", "--norc", str(script), *args],
                                cwd=work, env=dict(env, FAIL_AT=failure), text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        observed = events.read_text().splitlines()
        assert (result.returncode, observed) == (code, expected), (args, failure, observed, result.stdout)

    identity = ["ABCD123456", "org.example.AEQ", "42"]
    upload = ["--upload-internal", *identity]
    signed = ["archive", "verify", "verify"]
    run([], ["archive"])
    run(["--check"], ["archive"])
    run(["--signed", *identity], signed)
    run(upload, signed + ["internal"])
    run(upload, signed + ["internal"], 1, "upload")
    run(upload, ["archive", "verify"], 1, "signature")
    run(upload, ["archive"], 1, "build")
    run(upload, ["archive"], 1, "extension")
    run(["--upload-internal", identity[0], "local.aeq.pocket", "1"], [], 2)
    run(["--upload-internal"], [], 2)
    run(["--signed", "TEAM", "org.example.AEQ", "2"], [], 2)
    print("PASS isolated distribution checks with mock signing and TestFlight upload")


if __name__ == "__main__":
    if sys.argv[1] == "--mock":
        sys.exit(mock_tool(sys.argv[2], sys.argv[3:]))
    with tempfile.TemporaryDirectory(dir=Path.cwd() / ".build") as directory:
        check(Path(directory), Path(sys.argv[1]).resolve())
