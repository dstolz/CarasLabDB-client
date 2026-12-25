#!/usr/bin/env python3
"""Check the client's wiki (the folder wiki/) against itself and against the source.

    python tests/check_wiki.py                # prints "check_wiki: OK (...)"
    python tests/check_wiki.py --self-test    # each check finds the fault made for it

wiki/ holds the pages of the GitHub wiki, one Markdown file per page, and
help-topics.json, the map from a help topic to the page and heading that the
windows of +labclient open (labclient.Help). Checked, without a network:

  * every link inside the wiki, every https link to this wiki and every link to
    a file of this repository leads to a page or file, and a heading, that
    exist (a heading's anchor is made as GitHub makes it); a link to the
    server's or the app's wiki is to a page named in OTHER_WIKIS;
  * every topic of the map names a page and a heading (plain letters, digits
    and spaces, once on its page); its base_url is labclient.Help.Base;
  * every window of +labclient (a uifigure) has its Help button, F1 in its key
    handler and in its list of shortcuts, each naming a topic of the map;
  * every window of the Python package's browser (caraslabdb.gui) has its Help
    button, F1 and, for the two with a list of shortcuts, F1 in that list,
    each naming a topic of the map; the package's own copy of those topics
    (gui/help.py: an installed package has no wiki folder) says what the map
    says;
  * every page is in _Sidebar.md and Home.md and begins with its one
    first-level heading;
  * every phrase in bold is a text of a window, in LABELS with the file and the
    text that prove it, or emphasis listed in PLAIN (an entry no page uses
    fails too);
  * every call written in code, db.method( / db$method( / labclient.X.method(,
    exists in that client's source, as does every labclient class named and
    every CarasLabDB: or labclient: error identifier;
  * nothing that must not be public: an IPv4 address, an e-mail address, a
    Google document, a network or user's folder path, a host other than
    dbhost.example, an animal's id other than SUBJ-ID-0123.

Standard library only. Exit 0 when all is well, 1 with one line per problem.
"""
import ast
import json
import pathlib
import re
import sys

REPO = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "tests"))
import check_clients  # noqa: E402  (the three clients' methods, read as text)

SITE = "https://github.com/dstolz/CarasLabDB-client"
PKG = "matlab/+labclient/"
PANEL = PKG + "Panel.m"
CACHE = PKG + "CachePanel.m"
ASSIGN = PKG + "SubjectAssignDialog.m"
FORMAT = "caraslabdb-help-topics/1"
PYGUI = "python/src/caraslabdb/gui/"
BROWSER = PYGUI + "browser.py"
TAGS = PYGUI + "tags.py"
PYHELP = PYGUI + "help.py"

# The windows: the file, the uifigure's Tag, the topic its Help opens.
WINDOWS = [
    (PANEL, "LabClientPanel", "database_window"),
    (PANEL, "LabClientText", "record_details"),
    (CACHE, "LabClientCachePanel", "local_cache"),
    (CACHE, "LabClientCacheFetch", "fetch_folder"),
    (ASSIGN, "SubjectAssignDialog", "assign_subjects"),
]

# The windows of the Python package's browser that have a list of shortcuts:
# the file, the class, the topic its Help opens. HELP_BUTTONS: how many
# windows each file has in all (the small dialogs have Help and F1, no list).
PY_WINDOWS = [
    (BROWSER, "BrowserWidget", "python_browser"),
    (TAGS, "TagDialog", "python_browser_tags"),
]
HELP_BUTTONS = {BROWSER: 3, TAGS: 1}

# Pages of the two other wikis that this one links to ("" is the wiki itself).
OTHER_WIKIS = {
    "https://github.com/dstolz/CarasLabDB/wiki": {"", "Master-Log-for-Members"},
    "https://github.com/dstolz/CarasLabDB-app/wiki": {""},
}


def _button(path, label):
    return (label, path, f'"Text", "{label}"')


def _pybutton(path, label):
    return (label, path, f'self._button("{label}"')


# (phrase in bold, file, text the file must hold)
LABELS = [
    # the Database window
    _button(PANEL, "Use the lab database on this computer"),
    _button(PANEL, "Server"), _button(PANEL, "Port"), _button(PANEL, "Database"),
    _button(PANEL, "Your login"), _button(PANEL, "Your email (optional)"),
    _button(PANEL, "Lab time zone"), _button(PANEL, "Set password..."),
    _button(PANEL, "Test connection"), _button(PANEL, "Save"),
    _button(PANEL, "Browse..."), _button(PANEL, "Add"), _button(PANEL, "Remove / Register..."),
    _button(PANEL, "Local cache..."), _button(PANEL, "Send now"), _button(PANEL, "Retry"),
    _button(PANEL, "Hold"), _button(PANEL, "Release"), _button(PANEL, "Send as me"),
    _button(PANEL, "File as copy"), _button(PANEL, "Discard..."), _button(PANEL, "Details"),
    _button(PANEL, "Assign subjects..."), _button(PANEL, "Help"), _button(PANEL, "Close"),
    ("State", PANEL, "'State', 'Captured', 'What', 'Dataset', 'Note'"),
    ("Captured", PANEL, "'State', 'Captured', 'What', 'Dataset', 'Note'"),
    ("What", PANEL, "'State', 'Captured', 'What', 'Dataset', 'Note'"),
    ("Dataset", PANEL, "'State', 'Captured', 'What', 'Dataset', 'Note'"),
    ("Note", PANEL, "'State', 'Captured', 'What', 'Dataset', 'Note'"),
    # the Local cache window
    _button(CACHE, "Keep local copies of files on this computer"),
    _button(CACHE, "Folder"), _button(CACHE, "Layers"), _button(CACHE, "Fetch"),
    _button(CACHE, "Unit"), _button(CACHE, "Recheck"), _button(CACHE, "Limit (GB)"),
    _button(CACHE, "Keep free (GB)"), _button(CACHE, "Remove after (days)"),
    _button(CACHE, "Hash check every (days)"), _button(CACHE, "Largest file (GB)"),
    _button(CACHE, "Memory limit (GB)"), _button(CACHE, "Only roles"), _button(CACHE, "Never roles"),
    _button(CACHE, "Pin"), _button(CACHE, "Unpin"), _button(CACHE, "Remove"),
    _button(CACHE, "Verify"), _button(CACHE, "Check database"), _button(CACHE, "Tidy"),
    _button(CACHE, "Fetch folder..."), _button(CACHE, "Remove all..."),
    _button(CACHE, "Storage root"),
    ("File", CACHE, "'File', 'Size', 'Last used', 'Pinned', 'State'"),
    ("Size", CACHE, "'File', 'Size', 'Last used', 'Pinned', 'State'"),
    ("Last used", CACHE, "'File', 'Size', 'Last used', 'Pinned', 'State'"),
    ("Pinned", CACHE, "'File', 'Size', 'Last used', 'Pinned', 'State'"),
    # the subject window
    _button(ASSIGN, "Create subject"), _button(ASSIGN, "Assign to existing"),
    _button(ASSIGN, "Project"), _button(ASSIGN, "Species"), _button(ASSIGN, "Sex"),
    _button(ASSIGN, "Next subject"), _button(ASSIGN, "OK"), _button(ASSIGN, "Cancel"),
    # the Python package's browser
    _pybutton(BROWSER, "Refresh"), _pybutton(BROWSER, "Tags..."), _pybutton(BROWSER, "Columns..."),
    _pybutton(BROWSER, "Help"), _pybutton(BROWSER, "Close"), _pybutton(BROWSER, "Retry"),
    _pybutton(BROWSER, "Clear filters"),
    # its window for tags
    _pybutton(TAGS, "Add to all"), _pybutton(TAGS, "Remove"), _pybutton(TAGS, "Add"),
    _pybutton(TAGS, "Use the tag offered"),
]

# Emphasis and ordinary words.
PLAIN = {
    "Using the lab's programs", "Connecting a program", "Related wikis", "[Home](Home)",
    "client", "record", "sender", "status light", "reads", "local copy of files", "outbox", "timer",
    "once", "ends", "not", "held",
    "The program works without the database.", "Nothing recorded is lost.", "Nothing is written twice.",
    "Nothing is guessed.", "Nothing is sent during a run.", "It is off by default.", "It only reads.",
    "The bytes are the database's bytes.", "A program works the same with it on or off.",
    "One cache per computer", "It works offline.", "No path on your computer is ever recorded",
}

FORBIDDEN = [
    ("an IPv4 address", re.compile(r"(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?![\d.])")),
    ("an e-mail address", re.compile(r"[\w.+-]+@[\w-]+\.[A-Za-z][\w.]*")),
    ("a Google document", re.compile(r"(?:docs|drive|sheets)\.google\.com|/spreadsheets/|/document/d/")),
    ("a network path", re.compile(r"(?<!\\)\\\\[A-Za-z0-9]")),
    ("a path under a user's folder", re.compile(r"/home/\w|/Users/\w|[A-Za-z]:\\Users\\")),
    ("a host that is not dbhost.example", re.compile(
        r"""(?:\b(?:Server|host|PGHOST)\s*=\s*["']?(?!dbhost\.example\b)[\w.-]+"""
        r"""|postgres(?:ql)?://(?:[^@/\s]*@)?(?!dbhost\.example\b)[\w.-]+)""")),
    ("an animal's id that is not the example", re.compile(r"\bSUBJ-ID-(?!0123(?!\d))\w+")),
]

FENCE = re.compile(r"^```(\w*)[^\n]*\n(.*?)^```", re.S | re.M)
LINK = re.compile(r"\[((?:[^\[\]]|\[[^\[\]]*\])*)\]\(([^()\s]*)\)")


def slug(heading):
    """The anchor GitHub gives a heading (before a repeated one gets -1, -2, ...)."""
    text = LINK.sub(r"\1", heading.strip())
    text = re.sub(r"[`*]", "", text).lower()
    return re.sub(r"[^\w\- ]", "", text).replace(" ", "-")


def headings(markdown):
    """[(level, text, anchor)], headings in code blocks left out."""
    out, seen = [], {}
    for line in FENCE.sub("", markdown).splitlines():
        m = re.match(r"(#{1,6}) +(.*?)#* *$", line)
        if m:
            s = slug(m[2])
            n = seen.get(s, 0)
            seen[s] = n + 1
            out.append((len(m[1]), m[2], f"{s}-{n}" if n else s))
    return out


def prose(markdown):
    """MARKDOWN without its code."""
    return re.sub(r"`[^`\n]*`", "", FENCE.sub("", markdown))


def read(path):
    return (REPO / path).read_text(encoding="utf-8").replace("\r\n", "\n")


def read_all():
    wiki = {p.stem: p.read_text(encoding="utf-8").replace("\r\n", "\n")
            for p in sorted((REPO / "wiki").glob("*.md"))}
    topics = json.loads(read("wiki/help-topics.json"))
    sources = {p.relative_to(REPO).as_posix(): p.read_text(encoding="utf-8").replace("\r\n", "\n")
               for p in list((REPO / "matlab").rglob("*.m")) + list((REPO / PYGUI).glob("*.py"))}
    return wiki, topics, sources


def methods():
    return {"matlab": set(check_clients.matlab_methods()) | set(check_clients.ONLY_MATLAB),
            "python": set(check_clients.python_methods()) | set(check_clients.ONLY_PYTHON),
            "r": set(check_clients.r_methods()) | set(check_clients.ONLY_R)}


def check_calls(name, text, sources, known, bad):
    """Calls, classes and error identifiers written in code."""
    blocks = [(lang, body) for lang, body in FENCE.findall(text)]
    blocks += [("", span) for span in re.findall(r"`([^`\n]+)`", FENCE.sub("", text))]
    for lang, code in blocks:
        for method in re.findall(r"\bdb\.(\w+)\(", code):
            if lang == "python":
                ok = method in known["python"]
            elif lang == "matlab":
                ok = check_clients.snake(method) in known["matlab"]
            else:
                ok = method in known["python"] or check_clients.snake(method) in known["matlab"]
            if not ok:
                bad.append(f"{name}: db.{method}( is no method of that client")
        for method in re.findall(r"\bdb\$(\w+)\(", code):
            if method not in known["r"]:
                bad.append(f"{name}: db${method}( is no method of the R client")
        for cls, member, call in re.findall(r"\blabclient\.([A-Z]\w*)(?:\.(\w+))?(\()?", code):
            source = sources.get(PKG + cls + ".m")
            if source is None:
                bad.append(f"{name}: labclient.{cls} is no class of the package")
            elif member and not re.search(
                    rf"(?m)^\s*function\s+(?:(?:\[[^\]]*\]|\w+)\s*=\s*)?{member}\b|^\s+{member}\s*(?:\(|=)",
                    source):
                bad.append(f"{name}: labclient.{cls}.{member} is not in {cls}.m")
        for ident in re.findall(r"\b(?:CarasLabDB|labclient)(?::[A-Za-z]\w*)+", code):
            if not any(f'"{ident}"' in s for s in sources.values()):
                bad.append(f"{name}: no source raises {ident}")


def problems(wiki, topics, sources):
    bad = []
    pages = {n: t for n, t in wiki.items() if not n.startswith("_")}
    found = {n: headings(t) for n, t in pages.items()}
    anchors = {n: {a for _, _, a in h} for n, h in found.items()}

    # the map
    if topics.get("format") != FORMAT:
        bad.append(f"help-topics.json: the format is not {FORMAT}")
    base = re.search(r'Base = "([^"]*)"', sources[PKG + "Help.m"])[1]
    if topics.get("base_url") != base:
        bad.append("help-topics.json: base_url is not labclient.Help.Base")
    for key, t in topics.get("topics", {}).items():
        if not re.fullmatch(r"[a-z][a-z0-9_]*", key):
            bad.append(f"help-topics.json: {key} is no name jsondecode keeps as it is")
        if set(t) != {"page", "anchor", "label"}:
            bad.append(f"help-topics.json: {key} is not a page, anchor and label")
        elif t["page"] not in pages:
            bad.append(f"help-topics.json: {key}: no page {t['page']}")
        elif t["anchor"] is not None:
            hit = [h for h in found[t["page"]] if slug(h[1]) == t["anchor"]]
            if len(hit) != 1 or not re.fullmatch(r"[A-Za-z0-9]+(?: [A-Za-z0-9]+)*", hit[0][1]):
                bad.append(f"help-topics.json: {key}: {t['page']} has not one plain heading #{t['anchor']}")

    # the windows
    files = [p for p in sources if p.startswith(PKG)]
    for path in sorted(files):
        code = "\n".join(line for line in sources[path].splitlines() if not line.lstrip().startswith("%"))
        here = [w for w in WINDOWS if w[0] == path]
        if len(re.findall(r"\buifigure\(", code)) != len(here):
            bad.append(f"{path}: the windows (uifigure) are not those of WINDOWS here")
        for topic in re.findall(r'labclient\.Help\.(?:open|url)\("(\w+)"', code):
            if topic not in topics.get("topics", {}):
                bad.append(f"{path}: the topic {topic} is not in help-topics.json")
        if not here:
            continue
        if len(re.findall(r'uibutton\(\w+, "Text", "Help"', code)) != len(here):
            bad.append(f"{path}: not every window has its Help button")
        if len(re.findall(r"'F1       Help", code)) != len(here):
            bad.append(f"{path}: not every list of shortcuts has F1")
        for _, tag, topic in here:
            if f'"{tag}"' not in code:
                bad.append(f"{path}: no window {tag}")
            if not re.search(rf'key == "f1"\n\s*labclient\.Help\.open\("{topic}"', code):
                bad.append(f"{path}: F1 does not open {topic}")
            if not re.search(rf'"ButtonPushedFcn", @\(~, ~\) labclient\.Help\.open\("{topic}"', code):
                bad.append(f"{path}: the Help button does not open {topic}")

    # the windows of the Python package's browser
    kept = sources.get(PYHELP, "")
    if f'BASE = "{base}"' not in kept:
        bad.append(f"{PYHELP}: BASE is not labclient.Help.Base")
    found_topics = re.search(r"(?ms)^TOPICS: [^=]*= (\{.*?^\})", kept)
    try:
        copied = ast.literal_eval(found_topics[1]) if found_topics else None
    except (ValueError, SyntaxError):
        copied = None
    if not isinstance(copied, dict) or not copied:
        bad.append(f"{PYHELP}: TOPICS is not a table of topics")
        copied = {}
    for key, value in sorted(copied.items()):
        t = topics.get("topics", {}).get(key)
        if t is None:
            bad.append(f"{PYHELP}: the topic {key} is not in help-topics.json")
        elif value != (t.get("page"), t.get("anchor")):
            bad.append(f"{PYHELP}: the topic {key} is not the map's page and heading")
    for path, wanted in sorted(HELP_BUTTONS.items()):
        code = sources.get(path, "")
        buttons = len(re.findall(r'self\._button\("Help"|help_button\(self, ', code))
        if buttons != wanted:
            bad.append(f"{path}: not every window has its Help button")
        classes = len(re.findall(r"(?m)^class \w+\(QtWidgets\.(?:QDialog|QWidget)\):", code))
        if classes != wanted + (1 if path == BROWSER else 0):     # Browser holds a BrowserWidget
            bad.append(f"{path}: the windows are not those of HELP_BUTTONS here")
    for path, cls, topic in PY_WINDOWS:
        code = sources.get(path, "")
        if not re.search(rf"(?m)^class {cls}\(", code):
            bad.append(f"{path}: no window {cls}")
        if f'HELP_TOPIC = "{topic}"' not in code or topic not in copied:
            bad.append(f"{path}: the Help of {cls} does not open {topic}")
        if not re.search(r'"F1", self\.open_help', code):
            bad.append(f"{path}: F1 does not open the help of {cls}")
        if '("F1", "Help")' not in code:
            bad.append(f"{path}: the list of shortcuts of {cls} has no F1")

    # links
    listed = {"_Sidebar": set(), "Home": set()}
    for name, text in sorted(wiki.items()):
        for _, target in LINK.findall(prose(text)):
            url = target.partition("#")[0]
            if url == base or url.startswith(base + "/"):
                target = url[len(base) + 1:] + target[len(url):]
                target = target or "Home"
            elif target.startswith(SITE + "/"):
                rel, _, anchor = target[len(SITE) + 1:].partition("#")
                m = re.match(r"(?:blob|tree)/main/(.*?)/?$", rel)
                if not m or not (REPO / m[1]).exists():
                    bad.append(f"{name}: the link {target} leads to no file of the repository")
                elif anchor and anchor not in {a for _, _, a in headings(read(m[1]))}:
                    bad.append(f"{name}: the link {target} leads to no heading")
                continue
            elif target.startswith("https://"):
                other = [w for w in OTHER_WIKIS if url == w or url.startswith(w + "/")]
                if other and url[len(other[0]) + 1:] not in OTHER_WIKIS[other[0]]:
                    bad.append(f"{name}: {target} is no page of OTHER_WIKIS")
                elif not other and not re.match(r"https://github\.com/dstolz/CarasLabDB(?:-app)?$", target):
                    bad.append(f"{name}: a link to another place: {target}")
                continue
            page, _, anchor = target.partition("#")
            page = page or name
            if name in listed:
                listed[name].add(page)
            if page not in pages:
                bad.append(f"{name}: the link {target} leads to no page")
            elif anchor and anchor not in anchors[page]:
                bad.append(f"{name}: the link {target} leads to no heading")
    for name in sorted(pages):
        for where, links in listed.items():
            if name != where and name != "Home" and name not in links:
                bad.append(f"{name} is not linked from {where}.md")
        if not re.fullmatch(r"[A-Za-z0-9-]+", name):
            bad.append(f"{name}: a page's name is letters, digits and hyphens")
        if not pages[name].startswith("# ") or [h[0] for h in found[name]].count(1) != 1:
            bad.append(f"{name}: not one first-level heading, on the first line")

    # bold
    proven = {label for label, _, _ in LABELS}
    used = set()
    for name, text in sorted(wiki.items()):
        for phrase in re.findall(r"\*\*(.+?)\*\*", prose(text), flags=re.S):
            phrase = " ".join(phrase.split())
            used.add(phrase)
            if phrase not in proven | PLAIN:
                bad.append(f"{name}: **{phrase}** is in neither LABELS nor PLAIN")
    for label, path, proof in LABELS:
        if proof not in sources.get(path, ""):
            bad.append(f"LABELS: **{label}** is no longer in {path}")
    for phrase in sorted((proven | PLAIN) - used):
        bad.append(f"LABELS or PLAIN: no page says **{phrase}**")

    known = methods()
    for name, text in sorted(wiki.items()):
        check_calls(name, text, sources, known, bad)
        for what, pattern in FORBIDDEN:
            for m in pattern.finditer(text):
                bad.append(f"{name}: {what}: {m[0]}")
    return bad


def self_test():
    for heading, anchor in [("Records that need you", "records-that-need-you"), ("What's new?", "whats-new"),
                            ("5. Recording an event", "5-recording-an-event"),
                            ("`lab.event` & more", "labevent--more")]:
        assert slug(heading) == anchor, (heading, slug(heading))
    assert [a for _, _, a in headings("# A\n```\n# no\n```\n## A\n")] == ["a", "a-1"]

    wiki, topics, sources = read_all()
    assert problems(wiki, topics, sources) == [], problems(wiki, topics, sources)

    def faulty(expected, page="Home", add="", file=None, old="", new="", topic=None, base=None):
        w, s, t = dict(wiki), dict(sources), json.loads(json.dumps(topics))
        w[page] = w.get(page, "# " + page + "\n") + add
        if file:
            assert old in s[file], (file, old)
            s[file] = s[file].replace(old, new, 1)
        if topic:
            t["topics"]["extra"] = topic
        if base:
            t["base_url"] = base
        found = problems(w, t, s)
        assert any(expected in p for p in found), (expected, found)

    faulty("leads to no page", add="\n[x](No-Such-Page)\n")
    faulty("leads to no heading", add="\n[x](Glossary#nothing)\n")
    faulty("leads to no heading", add=f"\n[x]({SITE}/blob/main/INTEGRATING.md#nothing)\n")
    faulty("leads to no file", add=f"\n[x]({SITE}/blob/main/NOTHING.md)\n")
    faulty("is no page of OTHER_WIKIS", add="\n[x](https://github.com/dstolz/CarasLabDB/wiki/Nothing)\n")
    faulty("another place", add="\n[x](https://example.com/)\n")
    faulty("is not linked from _Sidebar.md", page="Orphan")
    faulty("not one first-level heading", add="\n# Second\n")
    faulty("in neither LABELS nor PLAIN", add="\n**Frobnicate**\n")
    faulty("is no longer in", file=PANEL, old='"Text", "Send as me"', new='"Text", "Send as you"')
    faulty("is no method of that client", add="\n```matlab\ndb.getNothing()\n```\n")
    faulty("is no method of that client", add="\n```python\ndb.getSubjects()\n```\n")
    faulty("is no method of the R client", add="\n```r\ndb$get_nothing()\n```\n")
    faulty("is no class of the package", add="\n`labclient.Nothing`\n")
    faulty("is not in Sync.m", add="\n`labclient.Sync.nothing()`\n")
    faulty("no source raises", add="\n`labclient:FileCache:Nothing`\n")
    faulty("has not one plain heading", topic={"page": "Home", "anchor": "nothing", "label": "x"})
    faulty("no page Nowhere", topic={"page": "Nowhere", "anchor": None, "label": "x"})
    faulty("base_url is not", base="https://example.com/wiki")
    faulty("not every window has its Help button", file=ASSIGN, old='"Text", "Help"', new='"Text", "Hulp"')
    faulty("F1 does not open", file=CACHE, old='key == "f1"', new='key == "f2"')
    faulty("Help button does not open", file=PANEL, old='@(~, ~) labclient.Help.open("database_window"',
           new='@(~, ~) obj.nothing("database_window"')
    faulty("not every list of shortcuts has F1", file=ASSIGN, old="'F1       Help", new="'F2       Help")
    faulty("are not those of WINDOWS", file=PANEL, old="methods (Static)", new="methods (Static)\n uifigure();")
    faulty("is not in help-topics.json", file=PANEL, old='open("record_details"', new='open("nothing"')
    faulty("is not the map's page and heading", file=PYHELP, old='"the-browser-window"',
           new='"another-heading"')
    faulty("is not in help-topics.json", file=PYHELP, old='"python_browser_tags": (',
           new='"python_nothing": (')
    faulty("BASE is not labclient.Help.Base", file=PYHELP, old='BASE = "https://github.com/',
           new='BASE = "https://example.com/')
    faulty("not every window has its Help button", file=TAGS, old='self._button("Help"',
           new='self._button("Hilfe"')
    faulty("not every window has its Help button", file=BROWSER,
           old="self.help_button = help_button(self, HELP_TOPIC)\n        self.ok_button",
           new="self.ok_button")
    faulty("are not those of HELP_BUTTONS", file=BROWSER, old="class Browser(QtWidgets.QDialog):",
           new="class Extra(QtWidgets.QDialog):\n    pass\n\n\nclass Browser(QtWidgets.QDialog):")
    faulty("F1 does not open the help of BrowserWidget", file=BROWSER,
           old='self._shortcut("F1", self.open_help)', new='self._shortcut("F2", self.open_help)')
    faulty("the list of shortcuts of TagDialog has no F1", file=TAGS, old='("F1", "Help"),',
           new='("F2", "Help"),')
    faulty("does not open python_browser_tags", file=TAGS, old='HELP_TOPIC = "python_browser_tags"',
           new='HELP_TOPIC = "python_browser"')
    faulty("is no longer in", file=BROWSER, old='self._button("Clear filters"',
           new='self._button("Show all"')
    faulty("an IPv4 address", add="\n10.1.2.3\n")
    faulty("an e-mail address", add="\nsomeone@lab.example.org\n")
    faulty("a Google document", add="\ndocs.google.com/x\n")
    faulty("a network path", add="\n`\\\\server\\share`\n")
    faulty("a path under a user's folder", add="\n`/home/someone/data`\n")
    faulty("a host that is not dbhost.example", add='\n`Server="nas.lab"`\n')
    faulty("a host that is not dbhost.example", add="\npostgres://jdoe@nas.lab/lab\n")
    faulty("not the example", add="\nSUBJ-ID-0777\n")
    print("check_wiki: self-test OK")


def main():
    if sys.argv[1:] == ["--self-test"]:
        self_test()
        return 0
    if sys.argv[1:]:
        sys.exit(__doc__)
    wiki, topics, sources = read_all()
    bad = problems(wiki, topics, sources)
    for line in bad:
        print(line)
    if bad:
        return 1
    print(f"check_wiki: OK ({len(wiki) - 2} pages, {len(topics['topics'])} topics, "
          f"{len(WINDOWS) + sum(HELP_BUTTONS.values())} windows)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
