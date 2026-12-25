"""The client wiki's page about a window of this package, opened in the web browser.

Every window of `caraslabdb.gui` has a Help button, and F1, which open the
window's section of the client's wiki. The topics are those of
wiki/help-topics.json in the client's repository; an installed package has
no wiki folder, so the ones its windows use are kept here (TOPICS), and the
repository's tests/check_wiki.py holds the two equal.

    url = help.url("python_browser")            # the address of a topic's page
    ok, message = help.open("python_browser")   # open it in the web browser
    help.settings()                             # {"enabled": True, "base_url": ""}
    help.settings(enabled=False)                # a computer without internet access
    help.settings(base_url="https://...")       # a copy of the wiki elsewhere; "" = the client's

`url` and `open` never raise: help must not get in the way of the window it
is about. A topic that is not known gives the wiki's Home page. When help is
switched off, or no browser can be opened, `open` says where the page is
instead. Only https addresses made here are opened, with nothing of the data
in them. The settings are one file of this computer, `python/help.json` in
the client folder (format `caraslabdb-python-help/1`).
"""

from __future__ import annotations

import json
import re
from typing import Any, Callable

from .. import roots as _roots

BASE = "https://github.com/dstolz/CarasLabDB-client/wiki"      # the client's wiki
BASE_PATTERN = re.compile(r"https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~/-]*)?")
FORMAT = "caraslabdb-python-help/1"

# topic -> (page, anchor or None): the topics of wiki/help-topics.json that
# this package's windows open.
TOPICS: dict[str, tuple[str, str | None]] = {
    "python_browser": ("Python-Browser", "the-browser-window"),
    "python_browser_tags": ("Python-Browser", "changing-tags"),
}

_opener: Callable[[str], Any] | None = None


def use_opener(opener: Callable[[str], Any] | None) -> Callable[[str], Any] | None:
    """Stand OPENER(url) in for the web browser (a test's); returns the one it replaces.

    None gives the web browser back.
    """
    global _opener
    before, _opener = _opener, opener
    return before


def _settings_file():
    return _roots.client_folder(create=False) / "python" / "help.json"


def settings(*, enabled: bool | None = None, base_url: str | None = None) -> dict:
    """Whether online help is used on this computer, and where it is.

    Returns {"enabled": bool (default True), "base_url": str ("" for the
    client's own wiki)}. With enabled= or base_url= they are stored;
    base_url must be an https address or "" (ValueError, and nothing is
    stored). Settings that cannot be read are the defaults.
    """
    kept = {"enabled": True, "base_url": ""}
    try:
        found = json.loads(_settings_file().read_text(encoding="utf-8"))
        if isinstance(found, dict) and found.get("format") == FORMAT:
            if isinstance(found.get("enabled"), bool):
                kept["enabled"] = found["enabled"]
            if isinstance(found.get("base_url"), str):
                kept["base_url"] = found["base_url"]
    except (OSError, ValueError):
        pass                            # no settings, or none that can be read: the defaults
    if enabled is None and base_url is None:
        return kept
    if enabled is not None:
        if not isinstance(enabled, bool):
            raise ValueError("enabled is True or False.")
        kept["enabled"] = enabled
    if base_url is not None:
        if not isinstance(base_url, str) or (base_url and not BASE_PATTERN.fullmatch(base_url)):
            raise ValueError("base_url is an https address, or \"\" for the client's wiki.")
        kept["base_url"] = base_url
    _roots.write_json_atomically(_settings_file(), dict(kept, format=FORMAT))
    return kept


def url(topic: Any, base: str = "") -> str:
    """The address of TOPIC's page and section; the Home page for a topic that is not known.

    BASE, when given, is the wiki's address in place of the one the settings
    name (which an address that is not https never replaces).
    """
    try:
        if not isinstance(base, str) or not base:
            base = settings()["base_url"]
        if not isinstance(base, str) or not base or not BASE_PATTERN.fullmatch(base):
            base = BASE
    except Exception:                   # help never gets in the way
        base = BASE
    base = base.rstrip("/")
    home = base + "/Home"
    try:
        page, anchor = TOPICS[topic]
        if not re.fullmatch(r"[A-Za-z0-9-]+", page):
            return home
        if anchor is None:
            return base + "/" + page
        if not re.fullmatch(r"[a-z0-9_-]+", anchor):
            return home
        return base + "/" + page + "#" + anchor
    except Exception:                   # a topic that is not known (or no topic at all)
        return home


def open(topic: Any, opener: Callable[[str], Any] | None = None) -> tuple[bool, str]:   # noqa: A001
    """Open the help of TOPIC in the web browser; (True, "") when it was opened.

    Otherwise (False, message): MESSAGE says why, with the page's address,
    for the window to show. Never an error. OPENER(url), when given, stands
    in for the web browser (as `use_opener` does for every call).
    """
    address = BASE
    try:
        address = url(topic)
        if not settings()["enabled"]:
            return False, ("Online help is switched off on this computer. The page is\n\n"
                           + address + "\n\nTo switch it on: "
                           "caraslabdb.gui.help.settings(enabled=True)")
        go = opener or _opener
        why = ""
        try:
            if go is None:
                import webbrowser
                opened = webbrowser.open(address)
            else:
                opened = go(address)
            if opened is None or opened is True:
                return True, ""
        except Exception as exc:        # no browser on this computer, say
            why = "\n\n" + " ".join(str(exc).split())
        return False, "The web browser could not be opened. The page is\n\n" + address + why
    except Exception as exc:            # help never gets in the way
        return False, ("Help could not be opened: " + " ".join(str(exc).split())
                       + "\n\nThe wiki is " + address)
