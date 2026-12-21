"""Python client for the Caras Lab metadata database (schema `lab`).

The counterpart of the MATLAB class @CarasLabDB; see CarasLabDB and
design_docs/python-r-clients.md.
"""

from ._errors import CarasLabDBError, CarasLabDBWarning
from ._rows import Rows
from ._values import (
    JsonText,
    display_tag,
    file_checksum,
    json_text,
    normalize_tag,
    normalize_variable_name,
    parse_tag,
    record_event_columns,
)
from .client import CarasLabDB

# The code version (27A, then 27B, ...). The package's metadata writes the
# letter as its place in the alphabet, 27.1: Python reads "27A" as a
# pre-release of 27.
__version__ = CarasLabDB.CLIENT_VERSION

__all__ = [
    "CarasLabDB",
    "CarasLabDBError",
    "CarasLabDBWarning",
    "JsonText",
    "Rows",
    "display_tag",
    "file_checksum",
    "json_text",
    "normalize_tag",
    "normalize_variable_name",
    "parse_tag",
    "record_event_columns",
]
