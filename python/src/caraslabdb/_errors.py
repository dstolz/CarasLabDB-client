"""Errors and warnings of the CarasLabDB Python client.

Every error this client raises by itself is a CarasLabDBError whose
`identifier` is the name the MATLAB class uses for the same condition
("eventNotFound" for MATLAB's CarasLabDB:eventNotFound), so a script written
against one client reads the same in the other. An error the *database*
raises (a constraint, a trigger, a missing privilege) is not wrapped: it
reaches the caller as the psycopg error, with the database's own message.
"""

from __future__ import annotations

import sys
import warnings


class CarasLabDBError(Exception):
    """An error raised by this client before or instead of a database error.

    identifier: the condition, e.g. "eventNotFound", "invalidValue",
    "idConflict" (the part after "CarasLabDB:" of the MATLAB identifier).
    """

    def __init__(self, identifier: str, message: str):
        super().__init__(message)
        self.identifier = identifier

    def __str__(self) -> str:
        return f"CarasLabDB:{self.identifier}: {super().__str__()}"


class CarasLabDBWarning(UserWarning):
    """A warning of this client. `identifier` names the condition."""

    def __init__(self, identifier: str, message: str):
        super().__init__(f"CarasLabDB:{identifier}: {message}")
        self.identifier = identifier


def warn(identifier: str, message: str) -> None:
    """Issue a CarasLabDBWarning attributed to the code that called the client."""
    level = 2
    frame = sys._getframe(1)
    while frame is not None and frame.f_globals.get("__name__", "").startswith(__package__ + "."):
        frame = frame.f_back
        level += 1
    warnings.warn(CarasLabDBWarning(identifier, message), stacklevel=level)


# The errors the server's write functions raise themselves, by SQLSTATE.
_SERVER_ERRORS = {"CLB01": "idConflict", "CLB02": "invalidValue", "CLB04": "fileWithdrawn",
                  "CLB05": "eventNotFound", "CLB06": "artifactNotFound",
                  "CLB07": "checksumMismatch", "CLB08": "fileRecordedGone",
                  "CLB09": "detailNotFound"}


def own_error(exc: Exception) -> Exception:
    """A server function's own error as this client's; any other error as it is."""
    identifier = _SERVER_ERRORS.get(getattr(exc, "sqlstate", None))
    if identifier is None:
        return exc
    diag = exc.diag
    message = diag.message_primary or str(exc)
    if diag.message_detail:
        message += " " + diag.message_detail
    return CarasLabDBError(identifier, message)
