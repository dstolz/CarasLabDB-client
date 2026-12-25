"""Changing the tags of the rows chosen in a browser: the rules, without any GUI toolkit.

The database decides what a tag may do (`lab.fn_tag`, through the client's
`add_tag`, `remove_tag` and `set_tag`): whether a namespace takes one value
or several, whether a tag can be removed, which kinds of row it fits. This
module repeats none of that. It reads the rows' tags and the vocabulary
through the client, says what the selection carries, checks what a person
typed against the vocabulary as it was read, and passes each change to the
client one row at a time, keeping the database's own words for a refusal.

    work = TagWork(db, "session", ids)
    work.read()                       # off the window's thread
    work.lines()                      # each tag, on how many of the rows
    work.judge("QC:Pass")             # Judged(tag="qc:pass", state="known", ...)
    work.add("qc:pass")               # [Outcome(entity_id, ok, message), ...]
"""

from __future__ import annotations

import dataclasses
from typing import Any, Sequence

from .._errors import CarasLabDBError
from .._values import display_tag, normalize_tag, parse_tag
from . import model

MAX_ROWS = 200          # more rows than this are not read or changed at once


class TooManyRows(ValueError):
    """More rows were chosen than tags are changed for at once."""


@dataclasses.dataclass(frozen=True)
class TagLine:
    """One tag the chosen rows carry: on `count` of `of` rows."""

    tag: str
    display: str
    namespace: str
    count: int
    of: int
    policy: str

    @property
    def on_all(self) -> bool:
        return self.count == self.of

    def where(self) -> str:
        return f"all {self.of}" if self.on_all else f"{self.count} of {self.of}"


@dataclasses.dataclass(frozen=True)
class Judged:
    """What a typed tag is, against the vocabulary as it was read.

    state  "known"      a registered tag that fits this kind of row
           "new"        not registered, in a namespace that takes new values:
                        adding it registers it (ask the person first)
           "refused"    it cannot be added from here; `why` says why
    tag    the tag as the database spells it ("" when it has no such spelling)
    offer  a registered tag the person may have meant ("" none); never applied
           unless the person takes it
    """

    state: str
    tag: str = ""
    why: str = ""
    offer: str = ""


@dataclasses.dataclass(frozen=True)
class Outcome:
    """What became of one change on one row: done, or refused with the database's words."""

    entity_id: str
    ok: bool
    message: str = ""


def database_message(exc: BaseException) -> str:
    """The reason an error gives, in the database's own words where it is the database's."""
    diag = getattr(exc, "diag", None)
    primary = getattr(diag, "message_primary", None)
    if primary:
        return " ".join(str(primary).split())
    if isinstance(exc, CarasLabDBError):
        return " ".join(str(exc.args[0]).split())
    text = " ".join(str(exc).split())
    return text or type(exc).__name__


class TagWork:
    """The tags of some rows of one kind, and the changes a person makes to them.

    DB is the client (its get_tag_namespaces, get_tags, get_entity_tags,
    add_tag, remove_tag and set_tag are all that is used). `read`, `add` and
    `remove` talk to the database and belong off the window's thread.
    """

    def __init__(self, db: Any, kind: str, ids: Sequence[Any]) -> None:
        if kind not in model.ENTITY_KINDS:
            raise ValueError(f"kind is one of {', '.join(model.ENTITY_KINDS)}.")
        seen: list[str] = []
        for entity_id in ids:
            text = str(entity_id)
            if entity_id is None or not text:
                raise ValueError("A chosen row has no id: its tags cannot be read.")
            if text not in seen:
                seen.append(text)
        if not seen:
            raise ValueError("No row is chosen.")
        if len(seen) > MAX_ROWS:
            raise TooManyRows(
                f"{len(seen)} rows are chosen; tags are changed for at most {MAX_ROWS} rows at "
                "once, so that each change can be shown row by row. Choose fewer rows.")
        self.db, self.kind, self.ids = db, kind, seen
        self.namespaces: dict[str, dict] = {}
        self.vocabulary: dict[str, dict] = {}       # registered tags that are not retired
        self.retired: set[str] = set()
        self.carried: dict[str, list[str]] = {}     # id -> the tags it carries now
        self.is_read = False

    # -- reading ------------------------------------------------------------

    def read(self) -> None:
        """Read the vocabulary and each chosen row's tags."""
        namespaces = {row["namespace"]: dict(row) for row in self.db.get_tag_namespaces()}
        every = list(self.db.get_tags(include_retired=True))
        retired = {row["tag"] for row in every if row.get("retired_at") is not None}
        vocabulary = {row["tag"]: dict(row) for row in every if row["tag"] not in retired}
        carried = {entity_id: [row["tag"] for row in self.db.get_entity_tags(self.kind, entity_id)]
                   for entity_id in self.ids}
        self.namespaces, self.vocabulary, self.retired = namespaces, vocabulary, retired
        self.carried = carried
        self.is_read = True

    def reread(self, ids: Sequence[str] | None = None) -> None:
        """Read again the tags of the rows IDS (default: all chosen rows)."""
        for entity_id in (self.ids if ids is None else ids):
            self.carried[entity_id] = [row["tag"]
                                       for row in self.db.get_entity_tags(self.kind, entity_id)]

    def has_person(self) -> bool:
        """Whether the connection names a person: without one a change is written with none."""
        return getattr(self.db, "current_person_id", None) is not None

    # -- what the selection carries, and what can be offered -----------------

    def fits(self, namespace: str) -> bool:
        """Whether NAMESPACE's tags can be put on this kind of row, as the vocabulary says."""
        found = self.namespaces.get(namespace)
        if found is None:
            return False
        applies = found.get("applies_to")
        kinds = applies.split(",") if isinstance(applies, str) else list(applies or [])
        return self.kind in [k.strip() for k in kinds]

    def policy(self, namespace: str) -> str:
        """A namespace's policy in words, as the database holds it: shown, never enforced here."""
        found = self.namespaces.get(namespace)
        if found is None:
            return ""
        one = "one value per row" if found.get("cardinality") == "single" else "several values per row"
        kept = "cannot be removed" if found.get("mutability") == "immutable" else "can be removed"
        new = "new values allowed" if found.get("open_vocabulary") else "registered values only"
        return f"{one}; {kept}; {new}"

    def lines(self) -> list[TagLine]:
        """Each tag a chosen row carries, with how many of the rows carry it; by tag."""
        counts: dict[str, int] = {}
        for entity_id in self.ids:
            for tag in set(self.carried.get(entity_id, [])):
                counts[tag] = counts.get(tag, 0) + 1
        made = []
        for tag in sorted(counts):
            namespace = tag.split(":", 1)[0]
            made.append(TagLine(tag=tag, display=display_tag(tag), namespace=namespace,
                                count=counts[tag], of=len(self.ids),
                                policy=self.policy(namespace)))
        return made

    def offered(self) -> list[str]:
        """The registered tags that fit this kind of row, as people write them; by tag."""
        return [display_tag(tag) for tag in sorted(self.vocabulary)
                if self.fits(tag.split(":", 1)[0])]

    def judge(self, typed: Any) -> Judged:
        """What TYPED is, against the vocabulary as it was read. Nothing is changed.

        The spelling is the package's own rule (normalize_tag: only A-Z are
        folded, nothing outside ASCII is replaced). A text that is no tag,
        but would be a registered one with its inner spaces as "_", or in
        the one namespace that has that value, comes back refused with that
        tag as `offer`: offered, never applied unseen.
        """
        if not isinstance(typed, str) or not typed.strip():
            return Judged("refused", why="No tag was typed.")
        try:
            tag = normalize_tag(typed)
        except CarasLabDBError as exc:
            return Judged("refused", why=database_message(exc), offer=self._offer(typed))
        namespace, _ = parse_tag(tag)
        if tag in self.retired:
            return Judged("refused", tag=tag,
                          why=f"{display_tag(tag)} is retired: it takes no new rows.")
        if namespace not in self.namespaces:
            return Judged("refused", tag=tag, why=f"There is no tag namespace {namespace}.",
                          offer=self._offer(typed))
        if not self.fits(namespace):
            return Judged("refused", tag=tag,
                          why=f"Tags of {namespace} are not for a {self.kind}.")
        if tag in self.vocabulary:
            return Judged("known", tag=tag)
        if self.namespaces[namespace].get("open_vocabulary"):
            return Judged("new", tag=tag, offer=self._offer(typed),
                          why=f"{display_tag(tag)} is not a registered tag: adding it registers it.")
        return Judged("refused", tag=tag, offer=self._offer(typed),
                      why=f"{display_tag(tag)} is not a registered tag, and {namespace} takes "
                          "registered values only. No tag is made here.")

    def _offer(self, typed: str) -> str:
        """A registered tag that fits and that TYPED may have meant, as people write it ("" none)."""
        candidates = []
        joined = "_".join(typed.split())
        for text in (joined, typed.strip()):
            try:
                candidates.append(normalize_tag(text))
            except CarasLabDBError:
                continue
        for tag in candidates:
            if tag in self.vocabulary and self.fits(tag.split(":", 1)[0]):
                return display_tag(tag)
        # a value typed without its namespace, when one namespace only has it
        for tag in candidates:
            if tag.startswith("tag:"):
                value = tag[4:]
                hits = [t for t in self.vocabulary
                        if t.split(":", 1)[1] == value and not t.startswith("tag:")
                        and self.fits(t.split(":", 1)[0])]
                if len(hits) == 1:
                    return hits[0]
        return ""

    # -- changes --------------------------------------------------------------

    def add(self, tag: str, ids: Sequence[str] | None = None) -> list[Outcome]:
        """Put TAG on the rows IDS (default: the chosen rows that do not carry it).

        One row at a time, through the client: `set_tag` in a namespace that
        takes one value per row (the database replaces the value there),
        `add_tag` otherwise. A row the database refuses keeps its tags and is
        reported with the database's message; the other rows are still done.
        """
        tag = normalize_tag(tag)
        namespace = tag.split(":", 1)[0]
        single = self.namespaces.get(namespace, {}).get("cardinality") == "single"
        todo = [i for i in (self.ids if ids is None else ids)
                if tag not in self.carried.get(i, [])]
        made = []
        for entity_id in todo:
            try:
                if single:
                    self.db.set_tag(self.kind, entity_id, tag)
                else:
                    self.db.add_tag(self.kind, entity_id, tag)
                made.append(Outcome(entity_id, True))
            except Exception as exc:        # the database's refusal, or the client's
                made.append(Outcome(entity_id, False, database_message(exc)))
        self._after(made)
        return made

    def remove(self, tag: str, ids: Sequence[str] | None = None) -> list[Outcome]:
        """Take TAG off the rows IDS (default: the chosen rows that carry it), one row at a time."""
        tag = normalize_tag(tag)
        todo = [i for i in (self.ids if ids is None else ids) if tag in self.carried.get(i, [])]
        made = []
        for entity_id in todo:
            try:
                self.db.remove_tag(self.kind, entity_id, tag)
                made.append(Outcome(entity_id, True))
            except Exception as exc:        # the database's refusal, or the client's
                made.append(Outcome(entity_id, False, database_message(exc)))
        self._after(made)
        return made

    def _after(self, made: list[Outcome]) -> None:
        """Read again what the rows that were touched carry: what is shown is what was read."""
        touched = [o.entity_id for o in made]
        if not touched:
            return
        try:
            self.reread(touched)
            # a tag registered on the way is vocabulary now
            every = list(self.db.get_tags(include_retired=True))
            self.retired = {row["tag"] for row in every if row.get("retired_at") is not None}
            self.vocabulary = {row["tag"]: dict(row) for row in every
                               if row["tag"] not in self.retired}
        except Exception:                   # what was changed is changed; the next read says it
            pass


def summarize(outcomes: Sequence[Outcome], verb: str, tag: str) -> str:
    """One sentence on a change: how many rows took it, and the refusals with their reasons."""
    done = sum(1 for o in outcomes if o.ok)
    refused = [o for o in outcomes if not o.ok]
    shown = display_tag(tag)
    if not outcomes:
        return f"{shown}: nothing to do, no chosen row needed it."
    rows = "row" if done == 1 else "rows"
    text = f"{shown}: {verb} on {done} {rows}."
    if refused:
        reasons: dict[str, int] = {}
        for o in refused:
            reasons[o.message] = reasons.get(o.message, 0) + 1
        parts = [f"{message} ({count} {'row' if count == 1 else 'rows'})"
                 for message, count in reasons.items()]
        text += f" Refused on {len(refused)}: " + "; ".join(parts)
    return text
