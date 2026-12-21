"""The build setting: the app's name, its bundle identifier, and its signing identity.

package-app, app-check, migration-check, cutover-check and cutover all read it here, so
a build and the checks on it agree on what the app is called.

The defaults are the public build: "We Eat Robots", com.weeatrobots.app, signed ad hoc.
A maker who wants a build of their own (another name beside the public app, or a
certificate so macOS keeps permissions across installs) sets any of:

  WER_APP_NAME        the app's name, without ".app"
  WER_BUNDLE_ID       the bundle identifier
  WER_SIGN_IDENTITY   a signing identity in the keychain, such as
                      "Apple Development: Your Name (TEAMID)"; empty signs ad hoc

in the environment, or as KEY=VALUE lines in a file: the one WER_BUILD_SETTINGS names,
or build.local.env at the repository's root (git ignores it; it may be a link to a file
kept elsewhere). The environment wins over the file. WER_BUILD_SETTINGS=none, or
--public on a script that takes it, ignores the file and builds the public app.

macOS keeps the calendar permission, Accessibility and the login item per identifier,
so two builds with different identifiers each ask once. Both use the same data folder
and must not run side by side.
"""
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOCAL_FILE = os.path.join(ROOT, "build.local.env")
DEFAULTS = {
    "WER_APP_NAME": "We Eat Robots",
    "WER_BUNDLE_ID": "com.weeatrobots.app",
    "WER_SIGN_IDENTITY": "",
}


def _read(path):
    values = {}
    with open(path) as f:
        for n, raw in enumerate(f, 1):
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            key, sep, value = line.partition("=")
            key, value = key.strip(), value.strip()
            if not sep or key not in DEFAULTS:
                raise SystemExit(f"build setting: {path}, line {n}: expected one of {', '.join(DEFAULTS)} as KEY=VALUE")
            if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
                value = value[1:-1]
            values[key] = value
    return values


def load(public=False):
    """The setting as a dict with name, app (the bundle's folder name), bundle_id,
    sign (empty for ad hoc) and source (where the values came from)."""
    values = dict(DEFAULTS)
    source = "the public defaults"
    named = os.environ.get("WER_BUILD_SETTINGS", "")
    if not public and named != "none":
        path = named or (LOCAL_FILE if os.path.exists(LOCAL_FILE) else "")
        if path:
            if not os.path.isfile(path):
                raise SystemExit(f"build setting: {path} is not a file")
            values.update(_read(path))
            source = path
        for key in DEFAULTS:
            if key in os.environ:
                values[key] = os.environ[key]
                if source == "the public defaults":
                    source = "the environment"
    name = values["WER_APP_NAME"].strip()
    bundle_id = values["WER_BUNDLE_ID"].strip()
    if not name or "/" in name or name.endswith(".app"):
        raise SystemExit(f"build setting: WER_APP_NAME {name!r} must be a plain name without .app")
    if not bundle_id or " " in bundle_id:
        raise SystemExit(f"build setting: WER_BUNDLE_ID {bundle_id!r} is not an identifier")
    return {"name": name, "app": name + ".app", "bundle_id": bundle_id,
            "sign": values["WER_SIGN_IDENTITY"].strip(), "source": source}


def default_app(public=False):
    """Where package-app puts the bundle unless told otherwise."""
    return os.path.join(ROOT, "dist", load(public)["app"])
