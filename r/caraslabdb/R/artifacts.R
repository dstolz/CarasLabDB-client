# Artifacts: registered files, their verifications, dispositions and lineage.
# Methods of CarasLabDB; see client.R.

DISPOSITIONS <- c("replaced", "moved", "deleted", "restored")

# ---------------------------------------------------------------------------
# Private
# ---------------------------------------------------------------------------

# Insert one lab.artifact row; carry tags if it supersedes. When VALUES sets
# supersedes, the predecessor's current tags are copied onto the new row, so
# the caller runs this inside a transaction: the artifact and its carried
# tags commit together.
CarasLabDB$set("private", "insert_artifact", function(values) {
  artifact_id <- private$insert_returning("artifact", values, "artifact_id")
  old <- stored_text(values$supersedes)
  if (is_provided(old)) private$carry_tags("artifact", old, artifact_id)
  artifact_id
})

# The insert list of the row that supersedes artifact ROW (read as text).
# Every column is carried forward except the regenerated ones (created_login
# is stamped by the database); supersedes points at ROW and created_by is
# the current person.
CarasLabDB$set("private", "artifact_successor", function(row) {
  successor <- row[!(names(row) %in% c("artifact_id", "created_at", "created_by",
                                       "created_login", "supersedes"))]
  successor <- put(successor, "supersedes", stored_text(row$artifact_id))
  set_if(successor, "created_by", private$by(NULL))
})

# ---------------------------------------------------------------------------
# Registration
# ---------------------------------------------------------------------------

# Register a file artifact produced by an event; returns the artifact_id.
#
# relative_path is the path under the storage root, genuinely relative and
# with forward slashes (the database rejects absolute paths, drive letters,
# backslashes and '..' segments). checksum is hex of the exact width the
# algorithm produces (sha256 / blake3: 64 characters, md5: 32); the database
# lower-cases it and rejects anything else. checksum_algo is "sha256" (the
# default), "md5" or "blake3". subject_id / session_id, where given, must be
# the producing event's.
#
# With supersedes =, the superseded artifact's current tags are copied onto
# the new row in the same transaction, and the database copies its current
# variables. To register a file from its path, with the relative path,
# checksum and size worked out, use add_artifact_from_file.
CarasLabDB$set("public", "add_artifact", function(
    produced_by_event_id, storage_root_id, relative_path, checksum, artifact_id = NULL,
    checksum_algo = NULL, size_bytes = NULL, role = NULL, format = NULL, subject_id = NULL,
    session_id = NULL, supersedes = NULL, attributes = NULL, created_by = NULL) {
  check_member(checksum_algo, c("sha256", "md5", "blake3"), "checksum_algo")
  values <- list(
    produced_by_event_id = required(check_uuid(produced_by_event_id, "produced_by_event_id"),
                                    "produced_by_event_id"),
    storage_root_id = required(as_integer(storage_root_id, "storage_root_id"),
                               "storage_root_id"),
    relative_path = required(as_text(relative_path, "relative_path"), "relative_path"),
    checksum = required(as_text(checksum, "checksum"), "checksum"))
  values <- set_if(values, "artifact_id", check_uuid(artifact_id, "artifact_id"))
  values <- set_if(values, "checksum_algo", as_text(checksum_algo, "checksum_algo"))
  values <- set_if(values, "size_bytes", as_integer(size_bytes, "size_bytes", minimum = 0))
  values <- set_if(values, "role", as_text(role, "role"))
  values <- set_if(values, "format", as_text(format, "format"))
  values <- set_if(values, "subject_id", as_text(subject_id, "subject_id"))
  values <- set_if(values, "session_id", check_uuid(session_id, "session_id"))
  values <- set_if(values, "supersedes", check_uuid(supersedes, "supersedes"))
  values <- set_if(values, "attributes", attributes)
  values <- set_if(values, "created_by", private$by(created_by, "created_by"))
  if ("supersedes" %in% names(values)) {
    # A correction: the row and its carried-forward tags in one transaction.
    return(private$transact(function() private$insert_artifact(values)))
  }
  private$insert_artifact(values)
})

# Register a file as an artifact, computing its size, checksum and path.
#
#   out <- db$add_artifact_from_file(
#     "/mnt/data/SUBJ-ID-0421/2026-07-02_pen1/raw.dat", produced_by_event_id = eid,
#     storage_root_id = 1, root_path = "/mnt/data", role = "raw")
#
# Works out, from the file itself, the size in bytes, the SHA-256 of the
# contents (a large recording takes as long as reading it once) and the path
# relative to root_path with forward slashes. root_path is where the storage
# root storage_root_id is mounted on THIS computer ("Z:\\data" on one
# machine, "/mnt/data" on another), so the stored path resolves on every
# machine; a file that is not under it raises CarasLabDB_fileNotUnderRoot.
# Nothing is written if any step fails, and the file is only read. A file
# that has another size once it is read (one still being written) raises
# CarasLabDB_fileReadIncomplete: the size registered is the size of the bytes
# the checksum is of. format defaults to the file's extension, lower case.
#
# Returns a list: artifact_id, checksum, checksum_algo ("sha256"),
# size_bytes and relative_path as registered.
#
# Checked on Linux. On Windows, check the first few files registered this
# way against a known hash (certutil -hashfile <file> SHA256) and the
# relative_path against the path you expect.
CarasLabDB$set("public", "add_artifact_from_file", function(
    file_path, produced_by_event_id, storage_root_id, root_path, artifact_id = NULL,
    role = NULL, format = NULL, session_id = NULL, subject_id = NULL, attributes = NULL) {
  place <- relative_to_root(file_path, root_path)
  if (!is_provided(format)) {
    extension <- tools::file_ext(place$file)
    format <- if (nzchar(extension)) tolower(extension) else NULL
  }
  measured <- measured_file(place$file)
  size_bytes <- measured$size_bytes
  checksum <- measured$checksum
  new_id <- self$add_artifact(
    produced_by_event_id = produced_by_event_id, artifact_id = artifact_id,
    storage_root_id = storage_root_id, relative_path = place$relative, checksum = checksum,
    checksum_algo = "sha256", size_bytes = size_bytes, role = role, format = format,
    subject_id = subject_id, session_id = session_id, attributes = attributes)
  list(artifact_id = new_id, checksum = checksum, checksum_algo = "sha256",
       size_bytes = size_bytes, relative_path = place$relative)
})

# Correct an artifact by inserting a superseding copy; returns the new
# artifact_id.
#
#   new <- db$supersede_artifact(old, overrides = list(role = "derived"))
#
# Reads the old row, carries every column forward exactly as stored except
# artifact_id and created_at (regenerated) and created_login (stamped by the
# database), applies the overrides (names are column names of lab.artifact;
# NULL or NA sets NULL), sets supersedes to the old id and created_by to the
# current person, and inserts the new row. A correction may keep the same
# file -- to fix role, format or session -- but the database still rejects a
# second active row for one file. The artifact's current tags are copied
# onto the new row in the same transaction (retired tags are skipped with a
# warning); its current variables are copied by the database.
CarasLabDB$set("public", "supersede_artifact", function(old_artifact_id, overrides = list()) {
  if ("supersedes" %in% names(overrides)) {
    caras_stop("supersedesNotOverridable",
               "supersedes is set by this method and cannot be overridden.")
  }
  old_id <- required(check_uuid(old_artifact_id, "old_artifact_id"), "old_artifact_id")
  found <- private$rows_as_text("artifact", "r.artifact_id = $1::uuid", old_id, "artifact_id")
  if (!length(found)) caras_stop("artifactNotFound", "No artifact with id ", old_artifact_id, ".")
  only_names(overrides, names(found[[1]]), "overrides")
  values <- private$artifact_successor(found[[1]])
  for (name in names(overrides)) {
    values <- put(values, name, column_value(name, overrides[[name]], "overrides"))
  }
  # The new row and its carried-forward tags commit together or not at all.
  private$transact(function() private$insert_artifact(values))
})

# ---------------------------------------------------------------------------
# Retrieval
# ---------------------------------------------------------------------------

# The clause that finds the rows at RELATIVE_PATH (get_artifacts,
# get_sessions): the path is compared as the database writes it,
# lab.fn_normalized_path(<given>), the one definition of a path's spelling,
# never as the text given. BOUND is the statement's binder.
CarasLabDB$set("private", "path_where", function(relative_path, bound) {
  paste0("relative_path = ", private$t("fn_normalized_path"), "(",
         bound$text(relative_path, "::text"), ")")
})

# Artifacts, newest first (created_at DESC, artifact_id).
#
# By default only active rows are returned (neither superseded nor
# retracted). active_only = FALSE reads lab.artifact_version: every version
# of every artifact, plus the columns superseded_by, is_current and
# is_retracted. present_only = TRUE reads lab.artifact_present instead:
# active rows whose file has not been recorded as replaced, moved or deleted
# since -- where a file is now.
#
# checksum is matched as the database stores it (surrounding white space
# dropped, hex lower-cased). storage_root_id and relative_path find a file by
# where it is, the path compared as the database writes it
# (lab.fn_normalized_path: 'S1\s1\a.mat' finds 'S1/s1/a.mat'); path_prefix
# keeps the rows whose relative_path starts with that text, exactly as given
# (a folder: end it with '/').
# tags / any_tags / not_tags filter on current tags (see get_events).
CarasLabDB$set("public", "get_artifacts", function(
    artifact_id = NULL, produced_by_event_id = NULL, subject_id = NULL, session_id = NULL,
    role = NULL, checksum = NULL, storage_root_id = NULL, relative_path = NULL,
    path_prefix = NULL, present_only = FALSE, active_only = NULL, limit = NULL, tags = NULL,
    any_tags = NULL, not_tags = NULL) {
  active <- private$active(active_only)
  table <- if (active) "artifact_active" else "artifact_version"
  if (isTRUE(present_only)) {
    if (!active) {
      invalid("present_only = TRUE needs active_only = TRUE: only a current row's file ",
              "can be present.")
    }
    table <- "artifact_present"
  }
  checksum <- as_text(checksum, "checksum")
  filters <- list(
    artifact_id = check_uuid(artifact_id, "artifact_id"),
    produced_by_event_id = check_uuid(produced_by_event_id, "produced_by_event_id"),
    subject_id = as_text(subject_id, "subject_id"),
    session_id = check_uuid(session_id, "session_id"),
    role = as_text(role, "role"),
    # The column holds lower(btrim(checksum)).
    checksum = if (is.null(checksum)) NULL else tolower(trimws(checksum)),
    storage_root_id = as_integer(storage_root_id, "storage_root_id"))
  bound <- binder()
  extra <- private$tag_where("artifact", tags, any_tags, not_tags, bound)
  relative_path <- as_text(relative_path, "relative_path")
  if (!is.null(relative_path)) extra <- c(extra, private$path_where(relative_path, bound))
  if (is_provided(path_prefix)) {
    # starts_with, never LIKE: '_' and '%' are ordinary characters in a path.
    extra <- c(extra, paste0("starts_with(relative_path, ",
                             bound$text(as_text(path_prefix, "path_prefix")), ")"))
  }
  private$select_from(table, filters, order_by = "created_at DESC, artifact_id",
                      limit = limit, bound = bound, extra = extra)
})

# Walk the provenance graph from an artifact (lab.fn_artifact_lineage).
# direction "up" returns ancestors (the events and artifacts this one was
# derived from), "down" descendants. With follow_corrections = TRUE (the
# default) the walk is over current rows and every id returned is the
# current version of that node; FALSE returns the rows exactly as recorded,
# superseded ones included. Columns depth, event_id, artifact_id, ordered by
# depth (0 = the artifact itself).
CarasLabDB$set("public", "artifact_lineage", function(artifact_id, direction = "up",
                                                      follow_corrections = TRUE) {
  if (!is.character(direction) || length(direction) != 1L ||
        !(direction %in% c("up", "down"))) {
    invalid("direction must be one of: up, down.")
  }
  artifact_id <- required(check_uuid(artifact_id, "artifact_id"), "artifact_id")
  follow <- flag_or(follow_corrections, "follow_corrections", TRUE)
  private$fetch(
    paste0("SELECT depth, event_id, artifact_id FROM ", private$t("fn_artifact_lineage"),
           "($1::uuid, $2, $3::boolean) ORDER BY depth, artifact_id, event_id"),
    list(artifact_id, direction, if (follow) "true" else "false"))
})

# The uniform produces / consumes edge list (a view).
CarasLabDB$set("public", "get_provenance_edges", function(from_id = NULL, to_id = NULL,
                                                          edge_type = NULL) {
  private$select_from(
    "provenance_edge", list(from_id = check_uuid(from_id, "from_id"),
                            to_id = check_uuid(to_id, "to_id"),
                            edge_type = as_text(edge_type, "edge_type")),
    order_by = "edge_type, from_id, to_id")
})

# ---------------------------------------------------------------------------
# Verification
# ---------------------------------------------------------------------------

# Record a checksum check ("ok", "missing" or "mismatch"); returns the
# verification_id. Through lab.fn_record_verification: a check whose result
# (status and observed checksum) differs from the latest result of the
# artifact's file is a new lab.artifact_verification row; a check that finds
# that result again is counted as a repeat of it
# (lab.artifact_verification_repeat) and the id returned is that result's
# row. get_artifact_verifications shows each row with n_checks and its
# latest check.
CarasLabDB$set("public", "add_artifact_verification", function(
    artifact_id, status, observed_checksum = NULL, verified_by = NULL, verified_at = NULL) {
  required(status, "status")
  check_member(status, c("ok", "missing", "mismatch"), "status")
  artifact_id <- required(check_uuid(artifact_id, "artifact_id"), "artifact_id")
  verified_at <- as_time(verified_at, "verified_at")
  bound <- binder()
  sql <- paste0(
    "SELECT verification_id FROM ", private$t("fn_record_verification"), "(",
    bound$text(artifact_id, "::uuid"), ", ", bound$text(as_text(status, "status")), ", ",
    bound$text(as_text(observed_checksum, "observed_checksum"), "::text"), ", ",
    if (is.null(verified_at)) "NULL::timestamptz" else bound$add(verified_at, "verified_at"),
    ", ", bound$text(private$by(verified_by, "verified_by"), "::uuid"), ")")
  as.numeric(private$fetch(sql, bound$values())$verification_id[1])
})

# Checksum verification history, newest first: one row per result found
# (lab.artifact_verification_history), verified_at / verified_by when it was
# first found, n_checks how many checks found it, last_verified_at /
# last_verified_by / last_verified_login the latest of them. With by_file =
# TRUE (needs artifact_id) the checks of the artifact's file: those recorded
# against any row describing the same (storage root, path, checksum), so a
# correction of the row does not hide its file's history.
CarasLabDB$set("public", "get_artifact_verifications", function(artifact_id = NULL,
                                                                by_file = FALSE) {
  artifact_id <- check_uuid(artifact_id, "artifact_id")
  order_by <- "verified_at DESC, verification_id DESC"
  if (!isTRUE(by_file)) {
    return(private$select_from("artifact_verification_history",
                               list(artifact_id = artifact_id),
                               order_by = order_by))
  }
  if (is.null(artifact_id)) invalid("by_file = TRUE needs artifact_id =.")
  bound <- binder()
  artifact <- private$t("artifact")
  same_file <- paste0(
    "artifact_id IN (SELECT f.artifact_id FROM ", artifact, " f JOIN ", artifact, " a ",
    "ON a.storage_root_id = f.storage_root_id AND a.relative_path = f.relative_path ",
    "AND a.checksum = f.checksum WHERE a.artifact_id = ", bound$text(artifact_id, "::uuid"),
    ")")
  private$select_from("artifact_verification_history", order_by = order_by, bound = bound,
                      extra = same_file)
})

# ---------------------------------------------------------------------------
# Disposition: what became of a registered file
# ---------------------------------------------------------------------------

# Record what became of a registered file; returns the disposition_id.
#
# disposition is "replaced" (other bytes are at the path now;
# successor_artifact_id, when given, is their row), "moved" (the bytes are
# elsewhere; successor_artifact_id is required: the row for the same checksum
# at the new path), "deleted", or "restored" (the same bytes are back at the
# path).
#
# The artifact row stays active: a disposition is not a correction and not a
# retraction. The file leaves lab.artifact_present
# (get_artifacts(present_only = TRUE)) and the integrity checks of files skip
# it. The database refuses a disposition that does not fit the file's state:
# disposing of a file already recorded as gone, or restoring one that is
# present.
CarasLabDB$set("public", "add_artifact_disposition", function(
    artifact_id, disposition, occurred_at, successor_artifact_id = NULL, note = NULL,
    attributes = NULL, recorded_by = NULL) {
  required(disposition, "disposition")
  check_member(disposition, DISPOSITIONS, "disposition")
  values <- list(
    artifact_id = required(check_uuid(artifact_id, "artifact_id"), "artifact_id"),
    disposition = as_text(disposition, "disposition"),
    occurred_at = required(as_time(occurred_at, "occurred_at"), "occurred_at"))
  values <- set_if(values, "successor_artifact_id",
                   check_uuid(successor_artifact_id, "successor_artifact_id"))
  values <- set_if(values, "note", as_text(note, "note"))
  values <- set_if(values, "attributes", attributes)
  values <- set_if(values, "recorded_by", private$by(recorded_by, "recorded_by"))
  as.numeric(private$insert_returning("artifact_disposition", values, "disposition_id"))
})

# The file-disposition log, or each file's latest disposition. By default
# the rows recorded against this artifact row, newest first.
# latest_per_file = TRUE reads lab.artifact_disposition_latest: the latest
# disposition of its file, whichever row of the file it was recorded against
# (no row: never disposed of).
CarasLabDB$set("public", "get_artifact_dispositions", function(
    artifact_id = NULL, disposition = NULL, latest_per_file = FALSE) {
  check_member(disposition, DISPOSITIONS, "disposition")
  filters <- list(artifact_id = check_uuid(artifact_id, "artifact_id"),
                  disposition = as_text(disposition, "disposition"))
  if (isTRUE(latest_per_file)) {
    return(private$select_from("artifact_disposition_latest", filters,
                               order_by = "artifact_id"))
  }
  private$select_from("artifact_disposition", filters, order_by = "disposition_id DESC")
})

# Record that an artifact's file is now at another path, with the same bytes.
#
# A file that has moved is not corrected and not retracted: its file is
# recorded as 'moved' in lab.artifact_disposition, which names the row of
# the same bytes at the new path. In one transaction:
#   1. The row of the file at its new path. An active row that already
#      describes it there (same storage root, path and checksum) is used, if
#      its file is present. Otherwise a new artifact row is registered, its
#      columns copied exactly as stored from the row of ARTIFACT_ID;
#      created_by is the current person. The new row does not supersede the
#      old one.
#   2. With observed_checksum =: one 'ok' verification of the row of step 1,
#      at verified_at -- the check the caller made of the bytes at the new
#      path. It must be the old row's checksum (CarasLabDB_checksumMismatch
#      otherwise, and nothing is written).
#   3. A 'moved' disposition of ARTIFACT_ID's file, successor the row of
#      step 1, at occurred_at, with note.
#   4. The old row's current tags and variables are carried onto the row of
#      step 1. Nothing of a row that was there already is overwritten: a tag
#      it has is not added again, a tag of a single-valued namespace in which
#      it has another tag is left out, and a variable it has keeps its value;
#      a retired tag is left out. Tags go through lab.fn_tag, noted "carried
#      forward from <ARTIFACT_ID>"; variables through lab.fn_carry_variables,
#      which keeps each value's set_at and set_by. What is left out is in
#      not_carried and a CarasLabDB_notCarried warning.
#
# Returns a list: successor_artifact_id, registered (TRUE when step 1
# inserted that row), verification_id (NA: none), disposition_id,
# tags_carried (the tags added), variables_carried (a count) and not_carried
# (what was left out, one sentence each).
#
# Errors (nothing is written): CarasLabDB_artifactNotFound (ARTIFACT_ID is
# not an active row), CarasLabDB_invalidValue (the new path is the old one,
# or verified_at is missing), CarasLabDB_checksumMismatch,
# CarasLabDB_fileRecordedGone (an active row describes these bytes at the new
# path, but its file is recorded as gone: record it 'restored' first).
CarasLabDB$set("public", "record_artifact_move", function(
    artifact_id, storage_root_id, relative_path, occurred_at, observed_checksum = NULL,
    verified_at = NULL, note = NULL) {
  artifact_id <- required(check_uuid(artifact_id, "artifact_id"), "artifact_id")
  storage_root_id <- required(as_integer(storage_root_id, "storage_root_id"),
                              "storage_root_id")
  relative_path <- required(as_text(relative_path, "relative_path"), "relative_path")
  if (!nzchar(trimws(relative_path))) invalid("relative_path is required.")
  occurred_at <- as_time(occurred_at, "occurred_at")
  if (is.null(occurred_at)) invalid("occurred_at is required: when the file moved.")
  checked <- is_provided(observed_checksum)
  verified_at <- as_time(verified_at, "verified_at")
  if (checked && is.null(verified_at)) {
    invalid("verified_at is required with observed_checksum: when the checksum was computed.")
  }
  if (!checked && !is.null(verified_at)) {
    invalid("verified_at is only recorded with observed_checksum: give the checksum computed.")
  }

  private$transact(function() {
    found <- private$rows_as_text("artifact_active", "r.artifact_id = $1::uuid", artifact_id,
                                  "artifact_id")
    if (!length(found)) {
      caras_stop("artifactNotFound", "No active artifact with id ", artifact_id,
                 ": a move is recorded against the current row.")
    }
    old <- found[[1]]
    old_checksum <- stored_text(old$checksum)
    # The new path as the database writes it (lab.fn_normalized_path, the one
    # definition): 'SUBJ-ID-0421\archive\raw.dat' is 'SUBJ-ID-0421/archive/raw.dat', and
    # 'SUBJ-ID-0421/s1/./raw.dat' is the path the file already has.
    given <- relative_path
    relative_path <- private$fetch(
      paste0("SELECT ", private$t("fn_normalized_path"), "($1::text) AS relative_path"),
      list(given))$relative_path[1]
    if (as.numeric(stored_text(old$storage_root_id)) == storage_root_id &&
          same_text(stored_text(old$relative_path), relative_path)) {
      invalid(given, " is the path artifact ", artifact_id,
              " already has: a move is to another path.")
    }
    observed <- NULL
    if (checked) {
      observed <- tolower(trimws(as_text(observed_checksum, "observed_checksum")))
      if (!same_text(observed, old_checksum)) {
        caras_stop("checksumMismatch", "The file at ", given, " has checksum ",
                   observed, ", not the ", old_checksum, " of artifact ", artifact_id,
                   ": it is not the same bytes, so it is not where that file moved.")
      }
    }

    # 1. The row of the bytes at the new path: an active one, or a new one.
    out <- list(successor_artifact_id = NA_character_, registered = FALSE,
                verification_id = NA_real_, disposition_id = NA_real_,
                tags_carried = character(0), variables_carried = 0,
                not_carried = character(0))
    there <- self$get_artifacts(storage_root_id = storage_root_id,
                                relative_path = relative_path, checksum = old_checksum,
                                active_only = TRUE)
    if (nrow(there)) {
      present <- self$get_artifacts(storage_root_id = storage_root_id,
                                    relative_path = relative_path, checksum = old_checksum,
                                    present_only = TRUE, active_only = TRUE)
      if (!nrow(present)) {
        caras_stop("fileRecordedGone", "Artifact ", there$artifact_id[1],
                   " describes these bytes at ", relative_path, ", but its file is recorded ",
                   "as replaced, moved or deleted. Record it 'restored' first, then the move.")
      }
      out$successor_artifact_id <- present$artifact_id[1]
    } else {
      values <- list(produced_by_event_id = old$produced_by_event_id,
                     storage_root_id = storage_root_id, relative_path = relative_path,
                     checksum = old$checksum, checksum_algo = old$checksum_algo)
      for (column in c("size_bytes", "role", "format", "subject_id", "session_id",
                       "attributes")) {
        values <- set_if(values, column, old[[column]])   # exact text; NULL left out
      }
      values <- set_if(values, "created_by", private$by(NULL))
      out$successor_artifact_id <- private$insert_returning("artifact", values, "artifact_id")
      out$registered <- TRUE
    }

    # 2. The check of the bytes at the new path, as the caller made it.
    if (checked) {
      out$verification_id <- self$add_artifact_verification(
        artifact_id = out$successor_artifact_id, status = "ok",
        observed_checksum = observed, verified_at = verified_at)
    }

    # 3. The old file: moved, to that row.
    out$disposition_id <- self$add_artifact_disposition(
      artifact_id = artifact_id, disposition = "moved", occurred_at = occurred_at,
      successor_artifact_id = out$successor_artifact_id, note = note)

    # 4. The old row's tags and variables, onto that row (last, so that a move
    #    the database refuses warns about nothing).
    utils::modifyList(out, private$carry_to_file(artifact_id, out$successor_artifact_id))
  })
})

# Record a copy of an artifact's file at another path: its row, its check and
# the copy record.
#
# A copy is the same bytes at another place, kept alongside the original:
# the original's row and file are not touched (a move is
# record_artifact_move). In one transaction:
#   1. The row of the copy at its path. An active row that already describes
#      it there (same storage root, path and checksum) is used, if its file is
#      present. Otherwise a new artifact row is registered, its columns copied
#      exactly as stored from the row of SOURCE_ARTIFACT_ID; created_by is the
#      current person. The new row does not supersede the source.
#   2. With observed_checksum =: one 'ok' verification of the row of step 1,
#      at verified_at -- the check the caller made of the copy. It must be the
#      source's checksum (CarasLabDB_checksumMismatch otherwise, and nothing
#      is written).
#   3. One lab.artifact_copy row: the file of step 1's row is a copy of the
#      file of SOURCE_ARTIFACT_ID, with note.
#   4. The source's current tags and variables are carried onto the row of
#      step 1, as record_artifact_move carries them (nothing of a row that was
#      there already is overwritten; what is left out is in not_carried and a
#      CarasLabDB_notCarried warning). From then on the two rows' tags and
#      variables are separate.
#
# The database refuses the copy record (and so the whole transaction) when
# the copy's file is already recorded as a copy of a file, or when a chain of
# copies would come back to where it started.
#
# Returns a list: copy_artifact_id, registered (TRUE when step 1 inserted
# that row), verification_id (NA: none), copy_id, tags_carried,
# variables_carried and not_carried.
#
# Errors (nothing is written): CarasLabDB_artifactNotFound
# (SOURCE_ARTIFACT_ID is not an active row), CarasLabDB_invalidValue (the new
# place is the source's, or verified_at is missing),
# CarasLabDB_checksumMismatch, CarasLabDB_fileRecordedGone (an active row
# describes these bytes at the new path, but its file is recorded as gone:
# record it 'restored' first).
CarasLabDB$set("public", "record_artifact_copy", function(
    source_artifact_id, storage_root_id, relative_path, observed_checksum = NULL,
    verified_at = NULL, note = NULL) {
  source_artifact_id <- required(check_uuid(source_artifact_id, "source_artifact_id"),
                                 "source_artifact_id")
  storage_root_id <- required(as_integer(storage_root_id, "storage_root_id"),
                              "storage_root_id")
  relative_path <- required(as_text(relative_path, "relative_path"), "relative_path")
  if (!nzchar(trimws(relative_path))) invalid("relative_path is required.")
  checked <- is_provided(observed_checksum)
  verified_at <- as_time(verified_at, "verified_at")
  if (checked && is.null(verified_at)) {
    invalid("verified_at is required with observed_checksum: when the checksum was computed.")
  }
  if (!checked && !is.null(verified_at)) {
    invalid("verified_at is only recorded with observed_checksum: give the checksum computed.")
  }

  private$transact(function() {
    found <- private$rows_as_text("artifact_active", "r.artifact_id = $1::uuid",
                                  source_artifact_id, "artifact_id")
    if (!length(found)) {
      caras_stop("artifactNotFound", "No active artifact with id ", source_artifact_id,
                 ": a copy is recorded against the current row.")
    }
    src <- found[[1]]
    src_checksum <- stored_text(src$checksum)
    given <- relative_path
    relative_path <- private$fetch(
      paste0("SELECT ", private$t("fn_normalized_path"), "($1::text) AS relative_path"),
      list(given))$relative_path[1]
    if (as.numeric(stored_text(src$storage_root_id)) == storage_root_id &&
          same_text(stored_text(src$relative_path), relative_path)) {
      invalid(given, " is the place of artifact ", source_artifact_id,
              " itself: a copy is at another path.")
    }
    observed <- NULL
    if (checked) {
      observed <- tolower(trimws(as_text(observed_checksum, "observed_checksum")))
      if (!same_text(observed, src_checksum)) {
        caras_stop("checksumMismatch", "The file at ", given, " has checksum ",
                   observed, ", not the ", src_checksum, " of artifact ", source_artifact_id,
                   ": it is not the same bytes, so it is not a copy of that file.")
      }
    }

    # 1. The row of the copy: an active one, or a new one.
    out <- list(copy_artifact_id = NA_character_, registered = FALSE,
                verification_id = NA_real_, copy_id = NA_real_,
                tags_carried = character(0), variables_carried = 0,
                not_carried = character(0))
    there <- self$get_artifacts(storage_root_id = storage_root_id,
                                relative_path = relative_path, checksum = src_checksum,
                                active_only = TRUE)
    if (nrow(there)) {
      present <- self$get_artifacts(storage_root_id = storage_root_id,
                                    relative_path = relative_path, checksum = src_checksum,
                                    present_only = TRUE, active_only = TRUE)
      if (!nrow(present)) {
        caras_stop("fileRecordedGone", "Artifact ", there$artifact_id[1],
                   " describes these bytes at ", relative_path, ", but its file is recorded ",
                   "as replaced, moved or deleted. Record it 'restored' first, then the copy.")
      }
      out$copy_artifact_id <- present$artifact_id[1]
    } else {
      values <- list(produced_by_event_id = src$produced_by_event_id,
                     storage_root_id = storage_root_id, relative_path = relative_path,
                     checksum = src$checksum, checksum_algo = src$checksum_algo)
      for (column in c("size_bytes", "role", "format", "subject_id", "session_id",
                       "attributes")) {
        values <- set_if(values, column, src[[column]])   # exact text; NULL left out
      }
      values <- set_if(values, "created_by", private$by(NULL))
      out$copy_artifact_id <- private$insert_returning("artifact", values, "artifact_id")
      out$registered <- TRUE
    }

    # 2. The check of the copy, as the caller made it.
    if (checked) {
      out$verification_id <- self$add_artifact_verification(
        artifact_id = out$copy_artifact_id, status = "ok",
        observed_checksum = observed, verified_at = verified_at)
    }

    # 3. The copy record.
    out$copy_id <- self$mark_artifact_copy(
      out$copy_artifact_id, source_artifact_id = source_artifact_id, note = note)

    # 4. The source's tags and variables, onto the copy's row (last, so that a
    #    copy the database refuses warns about nothing).
    utils::modifyList(out, private$carry_to_file(source_artifact_id, out$copy_artifact_id))
  })
})

# Carry an artifact's current tags and variables onto the row of its file at a
# new place, for record_artifact_move and record_artifact_copy, inside their
# transaction. Nothing of NEW_ID's own is changed: a tag it has is not added
# again; a retired tag, or one of a single-valued namespace in which NEW_ID
# has another tag, is left out; a variable it has keeps its value
# (lab.fn_carry_variables with p_skip_existing). Returns tags_carried,
# variables_carried and not_carried; warns CarasLabDB_notCarried when
# something was left out.
CarasLabDB$set("private", "carry_to_file", function(old_id, new_id) {
  out <- list(tags_carried = character(0), variables_carried = 0, not_carried = character(0))
  if (same_text(old_id, new_id)) return(out)
  tc <- private$t("tag_current")
  rows <- private$fetch(paste0(
    "SELECT c.tag, (t.retired_at IS NOT NULL) AS retired, ",
    "EXISTS (SELECT 1 FROM ", tc, " n WHERE n.entity_kind = 'artifact' ",
    "AND n.artifact_id = $1::uuid AND n.tag = c.tag) AS present, ",
    "(SELECT string_agg(n.tag, ', ' ORDER BY n.tag) FROM ", tc, " n ",
    "WHERE ns.cardinality = 'single' AND n.entity_kind = 'artifact' ",
    "AND n.artifact_id = $1::uuid AND n.namespace = c.namespace AND n.tag <> c.tag) AS other ",
    "FROM ", tc, " c JOIN ", private$t("tag"), " t ON t.tag = c.tag ",
    "JOIN ", private$t("tag_namespace"), " ns ON ns.namespace = t.namespace ",
    "WHERE c.entity_kind = 'artifact' AND c.artifact_id = $2::uuid ORDER BY c.tag"),
    list(new_id, old_id))
  for (k in seq_len(nrow(rows))) {
    tag <- rows$tag[k]
    if (isTRUE(as.logical(rows$present[k]))) next
    if (isTRUE(as.logical(rows$retired[k]))) {
      out$not_carried <- c(out$not_carried, paste0(
        "tag ", tag, ": it is retired, and a retired tag cannot be assigned"))
    } else if (!is.na(rows$other[k]) && nzchar(rows$other[k])) {
      out$not_carried <- c(out$not_carried, paste0(
        "tag ", tag, ": the row at the new place has ", rows$other[k],
        " in that single-valued namespace"))
    } else {
      private$fn_tag("artifact", new_id, tag, "add", paste0("carried forward from ", old_id),
                     private$by(NULL))
      out$tags_carried <- c(out$tags_carried, tag)
    }
  }
  vc <- private$t("variable_current")
  differ <- private$fetch(paste0(
    "SELECT s.variable, s.value AS was, n.value AS here FROM ", vc, " s JOIN ", vc, " n ",
    "ON n.entity_kind = s.entity_kind AND n.variable = s.variable ",
    "AND n.entity_id = $1::uuid::text WHERE s.entity_kind = 'artifact' ",
    "AND s.entity_id = $2::uuid::text AND n.value IS DISTINCT FROM s.value ",
    "ORDER BY s.variable"), list(new_id, old_id))
  for (k in seq_len(nrow(differ))) {
    out$not_carried <- c(out$not_carried, paste0(
      "variable ", differ$variable[k], ": the row at the new place has ", differ$here[k],
      " (kept), not ", differ$was[k]))
  }
  out$variables_carried <- as.numeric(private$fetch(paste0(
    "SELECT ", private$t("fn_carry_variables"), "('artifact', $1::uuid, $2::uuid, true) AS n"),
    list(old_id, new_id))$n[1])
  if (length(out$not_carried)) {
    caras_warn("notCarried", "Artifact ", old_id, ": not carried onto artifact ", new_id, ": ",
               paste(out$not_carried, collapse = "; "))
  }
  out
})

# Record that an artifact's file is a copy of another's; returns copy_id.
#
# One lab.artifact_copy row: the file of ARTIFACT_ID was copied from the file
# of source_artifact_id, and both are kept (a move is record_artifact_move).
# Both rows must already be registered; to register the copy's row and its
# check with the record, in one transaction, use record_artifact_copy. The
# database refuses a record that is not a copy: another checksum or
# algorithm, the same place, a file already recorded as a copy of a file, or
# a chain of copies that would come back to where it started. recorded_by is
# the current person unless named.
CarasLabDB$set("public", "mark_artifact_copy", function(
    artifact_id, source_artifact_id, note = NULL, recorded_by = NULL) {
  values <- list(
    artifact_id = required(check_uuid(artifact_id, "artifact_id"), "artifact_id"),
    source_artifact_id = required(check_uuid(source_artifact_id, "source_artifact_id"),
                                  "source_artifact_id"))
  values <- set_if(values, "note", as_text(note, "note"))
  values <- set_if(values, "recorded_by", private$by(recorded_by, "recorded_by"))
  as.numeric(private$insert_returning("artifact_copy", values, "copy_id"))
})

# The copy records (lab.artifact_copy), oldest first. artifact_id = gives what
# that row is a copy of, source_artifact_id = the copies made of it; as
# recorded, against the rows named then. lab.provenance_edge lists the same
# records as copy_of edges.
CarasLabDB$set("public", "get_artifact_copies", function(
    artifact_id = NULL, source_artifact_id = NULL) {
  filters <- list(artifact_id = check_uuid(artifact_id, "artifact_id"),
                  source_artifact_id = check_uuid(source_artifact_id, "source_artifact_id"))
  private$select_from("artifact_copy", filters, order_by = "copy_id")
})
