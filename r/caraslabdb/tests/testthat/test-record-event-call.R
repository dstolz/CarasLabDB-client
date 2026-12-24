# What the writes that are one call of a server function send, without a
# database: record_event (lab.fn_record_event), the corrections, a move and a
# copy.
#
# The client checks its arguments and makes one call of the server function
# (docs/architecture.md section 5). A subclass whose statements are kept
# stands in for the connection, so these tests read the one statement and the
# JSON text it carries.

PERSON <- "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
EVENT <- "11111111-2222-4333-8444-555555555555"
ARTIFACT <- "99999999-8888-4777-8666-555555555555"
ANSWER <- paste0('{"event_id": "', EVENT, '", "outcome": "inserted", "outputs": ',
                 '[{"artifact_id": "', ARTIFACT, '", "unchanged": true}], ',
                 '"skipped_inputs": [], "skipped_replaces": ["', ARTIFACT, '"]}')

stub_client <- function(reply = ANSWER) {
  Stub <- R6::R6Class(
    "Stub", inherit = CarasLabDB, cloneable = FALSE,
    public = list(
      sent = list(),
      initialize = function() self$current_person_id <- PERSON),
    private = list(
      fetch = function(sql, params = NULL) {
        self$sent[[length(self$sent) + 1L]] <- list(sql = sql, params = params)
        data.frame(answer = reply, stringsAsFactors = FALSE)
      },
      run = function(sql, params = NULL) 0L))                 # BEGIN, COMMIT
  Stub$new()
}

ny <- function(...) as.POSIXct(paste0("2026-07-02 ", ...), tz = "America/New_York")

record_stub <- function(db, ...) {
  args <- utils::modifyList(
    list(event_type = "analysis", event_id = EVENT, digest = toupper(sha("x")),
         occurred_at = ny("10:00:00")), list(...))
  do.call(db$record_event, args)
}

test_that("record_event makes one call of the server function with the record as JSON", {
  db <- stub_client()
  out <- record_stub(db, session_id = EVENT,
                     detail = list(pipeline_name = "p", status = "running"),
                     inputs = list(list(artifact_id = ARTIFACT, role = "raw")),
                     outputs = list(list(storage_root_id = 3, relative_path = "a\\b.mat",
                                         checksum = sha("c"), replaces = ARTIFACT)),
                     missing_inputs = "skip")
  expect_length(db$sent, 1L)
  call <- db$sent[[1]]
  expect_match(call$sql, "lab.fn_record_event($1::jsonb, $2, $3::boolean)", fixed = TRUE)
  expect_equal(call$params[[2]], sha("x"))             # lower case, as the table keeps it
  expect_equal(call$params[[3]], "true")
  sent <- jsonlite::fromJSON(call$params[[1]], simplifyVector = FALSE)
  expect_equal(sent, list(
    event_id = EVENT, event_type = "analysis", occurred_at = "2026-07-02T14:00:00.000000+00:00",
    session_id = EVENT, recorded_by = PERSON,
    detail = list(pipeline_name = "p", status = "running"),
    inputs = list(list(artifact_id = ARTIFACT, role = "raw")),
    outputs = list(list(storage_root_id = 3L, relative_path = "a\\b.mat",
                        checksum = sha("c"), replaces = ARTIFACT))),
    ignore_attr = TRUE)
  # The answer, as the list the client has always returned.
  expect_equal(out, list(event_id = EVENT, outcome = "inserted", output_ids = ARTIFACT,
                         unchanged = TRUE, skipped_inputs = character(),
                         skipped_replaces = ARTIFACT))
})

test_that("a record names its work as a member of its own, and a key of another shape is refused", {
  db <- stub_client()
  record_stub(db, work_key = c(key = "curation:run-1:2026-07-02T15:30:00.000+00:00"))
  expect_match(db$sent[[1]]$params[[1]],
               '"work_key": "curation:run-1:2026-07-02T15:30:00.000+00:00"', fixed = TRUE)
  db <- stub_client()
  record_stub(db, work_key = NULL)
  record_stub(db, work_key = NA)
  expect_no_match(db$sent[[1]]$params[[1]], "work_key")
  expect_no_match(db$sent[[2]]$params[[1]], "work_key")
  db <- stub_client()
  for (bad in list("two words", "", "caf\u00e9", strrep("k", 201), "tab\there", 7)) {
    expect_caras(record_stub(db, work_key = bad), "invalidValue")
  }
  expect_length(db$sent, 0L)
  record_stub(db, work_key = strrep("k", 200))
  expect_length(db$sent, 1L)
})

test_that("a second record of one work is answered with the event it is, and NA for a file not there", {
  db <- stub_client(paste0('{"event_id": "', ARTIFACT, '", "outcome": "same_work", "outputs": ',
                           '[{"artifact_id": "', EVENT, '", "unchanged": true}, ',
                           '{"artifact_id": null, "unchanged": false}], ',
                           '"skipped_inputs": ["', EVENT, '"], "skipped_replaces": []}'))
  out <- record_stub(db, work_key = "w", outputs = list(
    list(storage_root_id = 1, relative_path = "a.npy", checksum = sha("a")),
    list(storage_root_id = 1, relative_path = "b.tsv", checksum = sha("b"))))
  expect_equal(out, list(event_id = ARTIFACT, outcome = "same_work",
                         output_ids = c(EVENT, NA_character_), unchanged = c(TRUE, FALSE),
                         skipped_inputs = EVENT, skipped_replaces = character()))
})

test_that("an empty detail is an object, and no outputs an empty array", {
  db <- stub_client()
  record_stub(db)
  text <- db$sent[[1]]$params[[1]]
  expect_match(text, '"detail": {}', fixed = TRUE)
  expect_match(text, '"inputs": []', fixed = TRUE)
  expect_match(text, '"outputs": []', fixed = TRUE)
})

test_that("an empty list() given for a JSON object inside a record is {}", {
  # R cannot tell {} from []: an unnamed empty list would be written as an
  # array, which lab.fn_record_event refuses for these members.
  db <- stub_client()
  record_stub(db, attributes = list(),
              detail = list(pipeline_name = "p", parameters = list(), environment = list()),
              outputs = list(list(storage_root_id = 3, relative_path = "a.mat",
                                  checksum = sha("c"), attributes = list())))
  text <- db$sent[[1]]$params[[1]]
  expect_match(text, '"attributes": {}, ', fixed = TRUE)           # the event's
  expect_match(text, '"parameters": {}', fixed = TRUE)
  expect_match(text, '"environment": {}', fixed = TRUE)
  expect_match(text, '"attributes": {}}]', fixed = TRUE)           # the output's
  expect_false(grepl('"(attributes|parameters|environment)": \\[', text))
  db <- stub_client()
  record_stub(db, event_type = "recording", detail = list(hardware_config = list()))
  expect_match(db$sent[[1]]$params[[1]], '"detail": {"hardware_config": {}}', fixed = TRUE)
  # what is given is written as given: a list with members, JSON text
  db <- stub_client()
  record_stub(db, detail = list(parameters = list(a = list()), environment = json_text("[]")))
  expect_match(db$sent[[1]]$params[[1]], '"parameters": {"a": []}, "environment": []',
               fixed = TRUE)
})

test_that("every number keeps all its digits", {
  skip_if_not_installed("bit64")
  db <- stub_client()
  big <- bit64::as.integer64("9223372036854775807")     # the largest bigint
  record_stub(db,
              attributes = list(gain = 0.1 + 0.2, big = big, whole = 72, third = 1 / 3),
              detail = list(parameters = json_text('{"Th": [9, 3], "fs": 30000.0, "gain": 0.19500}')),
              outputs = list(list(storage_root_id = 1, relative_path = "x", checksum = sha("c"),
                                  size_bytes = big)))
  text <- db$sent[[1]]$params[[1]]
  expect_match(text, '"big": 9223372036854775807', fixed = TRUE)
  expect_match(text, '"size_bytes": 9223372036854775807', fixed = TRUE)
  expect_match(text, '"gain": 0.30000000000000004', fixed = TRUE)
  expect_match(text, '"whole": 72,', fixed = TRUE)
  expect_match(text, paste0('"third": ', number_text(1 / 3)), fixed = TRUE)
  # A json_text() goes in as written, spaces and trailing zeros included.
  expect_match(text, '{"Th": [9, 3], "fs": 30000.0, "gain": 0.19500}', fixed = TRUE)
})

test_that("a time that is not a date-time is refused before any call", {
  db <- stub_client()
  expect_caras(record_stub(db, occurred_at = "2026-07-02 10:00:00"), "invalidValue")
  expect_caras(record_stub(db, detail = list(started_at = "2026-07-02 10:00")), "invalidValue")
  expect_caras(record_stub(db, recorded_at = "2026-07-02 10:00"), "invalidValue")
  expect_length(db$sent, 0L)
})

test_that("a fraction in a whole-number column is refused before any call", {
  db <- stub_client()
  expect_caras(record_stub(db, outputs = list(list(storage_root_id = 1, relative_path = "x",
                                                   checksum = sha("c"), size_bytes = 10.5))),
               "invalidValue")
  expect_caras(db$record_event("recording", event_id = EVENT, digest = sha("d"),
                               occurred_at = ny("10:00:00"), detail = list(n_channels = 4.5)),
               "invalidValue")
  expect_length(db$sent, 0L)
})

driver_error <- function(...) {
  simpleError(paste0("Failed to fetch row : ERROR:  ", ...))
}

test_that("the function's own errors become the client's, with the database's reason", {
  invalid <- driver_error('the record cannot be stored: detail.status: bad\n',
                          'DETAIL:  [{"field": "detail.status", "problem": "bad"}]\n',
                          'CONTEXT:  PL/pgSQL function lab.fn_record_event line 1\n')
  caught <- tryCatch(record_event_failure(invalid), error = function(e) e)
  expect_s3_class(caught, "CarasLabDB_invalidValue")
  expect_match(conditionMessage(caught), "detail.status: bad", fixed = TRUE)
  expect_match(conditionMessage(caught), '"problem": "bad"', fixed = TRUE)
  expect_no_match(conditionMessage(caught), "CONTEXT")

  conflict <- driver_error("event ", EVENT, " is in the database already as a different ",
                           "record (digest abc, not def)\nHINT:  Nothing was written.\n")
  expect_caras(record_event_failure(conflict), "idConflict")
  withdrawn <- driver_error("outputs[0]: no active row describes the file a/b.mat (storage ",
                            "root 1, checksum c); it is registered only by artifact ", ARTIFACT,
                            ", which was retracted.\n")
  expect_caras(record_event_failure(withdrawn), "fileWithdrawn")
})

test_that("a driver that gives the SQLSTATE is believed, whatever the words", {
  coded <- function(state, ...) {
    structure(class = c(paste0("RPostgres_error_", state), "RPostgres_error", "error", "condition"),
              list(message = paste0("Failed to fetch row : ", ...), call = NULL))
  }
  invalid <- coded("CLB02", "the record cannot be stored: detail.status: bad\n",
                   "i SQLSTATE: CLB02\n",
                   'i Detail: [{"field": "detail.status", "problem": "bad"}]\n',
                   "i Context: PL/pgSQL function lab.fn_record_event line 1")
  caught <- tryCatch(record_event_failure(invalid), error = function(e) e)
  expect_s3_class(caught, "CarasLabDB_invalidValue")
  expect_match(conditionMessage(caught), '"problem": "bad"', fixed = TRUE)
  expect_no_match(conditionMessage(caught), "SQLSTATE|Context")
  expect_caras(record_event_failure(coded("CLB01", "worded otherwise")), "idConflict")
  expect_caras(record_event_failure(coded("CLB04", "worded otherwise")), "fileWithdrawn")
  expect_caras(record_event_failure(coded("CLB05", "worded otherwise")), "eventNotFound")
  expect_caras(record_event_failure(coded("CLB06", "worded otherwise")), "artifactNotFound")
  expect_caras(record_event_failure(coded("CLB07", "worded otherwise")), "checksumMismatch")
  expect_caras(record_event_failure(coded("CLB08", "worded otherwise")), "fileRecordedGone")
  expect_caras(record_event_failure(coded("CLB09", "worded otherwise")), "detailNotFound")
  withdrawn <- expect_caras(record_event_failure(coded(
    "CLB10", "worded otherwise\n", "i SQLSTATE: CLB10\n", "i Hint: enter it again\n",
    "i Context: PL/pgSQL function")), "entryWithdrawn")
  expect_equal(conditionMessage(withdrawn),
               "CarasLabDB:entryWithdrawn: worded otherwise enter it again")
  expect_caras(colony_refusal(coded("CLB11", "worded otherwise")), "colonyInMasterLog")
  joined <- expect_caras(record_event_failure(coded(
    "CLB14", "worded otherwise\n", "i SQLSTATE: CLB14\n", "i Hint: a person decides\n",
    "i Context: PL/pgSQL function")), "workConflict")
  expect_equal(conditionMessage(joined),
               "CarasLabDB:workConflict: worded otherwise a person decides")
  other <- coded("23503", "the record cannot be stored: not the function's")
  expect_identical(tryCatch(record_event_failure(other), error = function(e) e), other)
})

test_that("every other database error is left as it is", {
  for (text in c('insert or update on table "event_input" violates foreign key constraint',
                 "deadlock detected", "permission denied for table event",
                 "the record cannot be stored", "no ERROR marker at all")) {
    error <- driver_error(text, "\n")
    caught <- tryCatch(record_event_failure(error), error = function(e) e)
    expect_identical(caught, error)
    expect_false(inherits(caught, "CarasLabDBError"))
  }
})

# The words the drivers put before the server's text.
DRIVERS <- c("Failed to fetch row : ", "Failed to fetch row: ", "Failed to prepare query : ",
             "RPosgreSQL error: could not Retrieve the result : ",
             "RPosgreSQL error: could not run statement: ")

test_that("each function's error is recognised by how the server's message begins", {
  messages <- list(
    idConflict = paste("event", EVENT, "is in the database already as a different record (x)"),
    invalidValue = "the record cannot be stored: event.note: is not a column of lab.event",
    fileWithdrawn = "outputs[0]: no active row describes the file a.dat",
    eventNotFound = paste("no event with id", EVENT),
    artifactNotFound = paste("no artifact with id", ARTIFACT),
    artifactNotFound = paste("no active artifact with id", ARTIFACT, ": a move is recorded"),
    checksumMismatch = "the file at a/b.dat has checksum c, not the d of artifact x",
    fileRecordedGone = "the file is recorded as gone: artifact x describes these bytes",
    detailNotFound = paste("no detail row for event", EVENT, "(type birth)"),
    entryWithdrawn = paste("entry", EVENT, "has been withdrawn, so it cannot be corrected"),
    colonyInMasterLog = paste("colony records are entered in the master log until cut-over:",
                              "subject SUBJ-ID-0123 was not added"),
    workConflict = paste0("the work is recorded already as event ", EVENT, ", and this record ",
                          "cannot join it: that event was retracted"))
  for (driver in DRIVERS) {
    for (i in seq_along(messages)) {
      error <- simpleError(paste0(driver, "ERROR:  ", messages[[i]], "\nDETAIL:  why\n",
                                  "CONTEXT:  PL/pgSQL function\n"))
      caught <- expect_caras(record_event_failure(error), names(messages)[i])
      # The server's reason and detail, without the driver's words.
      expect_equal(conditionMessage(caught),
                   paste0("CarasLabDB:", names(messages)[i], ": ", messages[[i]], " why"))
      # The same words quoted from a value, not at the beginning of the reason.
      for (text in c(paste0("value ERROR:  ", messages[[i]]),
                     paste0("value too long\nDETAIL:  ERROR:  ", messages[[i]]),
                     paste0("value too long\n", messages[[i]]),
                     paste0("could not take: ERROR:  ", messages[[i]]))) {
        other <- simpleError(paste0(driver, "ERROR:  ", text, "\n"))
        expect_identical(tryCatch(record_event_failure(other), error = function(e) e), other)
        expect_null(colony_refusal(other))
      }
      # Of all of them, a plain statement's error is named for one only.
      if (names(messages)[i] == "colonyInMasterLog") {
        expect_caras(colony_refusal(error), "colonyInMasterLog")
      } else {
        expect_null(colony_refusal(error))
      }
    }
  }
})

# ---------------------------------------------------------------------------
# Corrections, moves and copies: argument checks and one call each
# ---------------------------------------------------------------------------

test_that("a correction of an event is one call", {
  db <- stub_client(paste0('{"event_id": "', ARTIFACT, '", "inputs_carried": 0, ',
                           '"tags_carried": [], "retired_tags": [], "artifacts": []}'))
  expect_identical(db$supersede_event(EVENT, notes = "x",
                                      detail_overrides = list(weight_g = 71.9, water_ml = NULL,
                                                              health_status = NA)), ARTIFACT)
  expect_identical(db$add_husbandry_event(occurred_at = ny("10:00:00"), measure = "weight",
                                          weight_g = 72, supersedes = EVENT,
                                          carry_inputs = FALSE), ARTIFACT)
  expect_length(db$sent, 2L)
  expect_match(db$sent[[1]]$sql, paste0("lab.fn_supersede_event($1::uuid, $2::jsonb, $3::jsonb, ",
                                        "$4::boolean, $5::boolean, $6::uuid)"), fixed = TRUE)
  expect_equal(as.character(db$sent[[1]]$params),
               c(EVENT, '{"notes": "x"}',
                 '{"weight_g": 71.9, "water_ml": null, "health_status": null}',
                 "true", "true", PERSON))
  expect_equal(as.character(db$sent[[2]]$params),
               c(EVENT, paste0('{"event_type": "husbandry", ',
                               '"occurred_at": "2026-07-02T14:00:00.000000+00:00", ',
                               '"recorded_by": "', PERSON, '"}'),
                 '{"measure": "weight", "weight_g": 72}', "false", "false", PERSON))
})

test_that("a correction of an artifact is one call, and says which tags are not carried", {
  db <- stub_client(paste0('{"artifact_id": "', EVENT, '", "tags_carried": [], ',
                           '"retired_tags": ["topic:x", "topic:y"]}'))
  expect_warning(new <- db$supersede_artifact(ARTIFACT, overrides = list(format = NA)),
                 paste0("artifact ", EVENT, " supersedes ", ARTIFACT, ", whose retired tag(s) ",
                        "topic:x, topic:y were not carried forward"), fixed = TRUE,
                 class = "CarasLabDB_retiredTagsNotCarried")
  expect_identical(new, EVENT)
  expect_match(db$sent[[1]]$sql,
               "lab.fn_supersede_artifact($1::uuid, $2::jsonb, $3::boolean, $4::uuid)",
               fixed = TRUE)
  expect_equal(as.character(db$sent[[1]]$params),
               c(ARTIFACT, '{"format": null}', "true", PERSON))
})

test_that("a move and a copy are one call, and answer with the documented list", {
  # The members of a jsonb value come in an order of the database's.
  reply <- function(new, log, check, tags, left) {
    paste0('{"', log, '": 3, "', new, '": "', EVENT, '", "registered": true, "not_carried": ', left,
           ', "tags_carried": ', tags, ', "verification_id": ', check, ', "variables_carried": 0}')
  }
  stamp <- "2026-07-02T14:00:00.000000+00:00"
  db <- stub_client(reply("successor_artifact_id", "disposition_id", "7", '["tag:pilot"]', "[]"))
  out <- db$record_artifact_move(ARTIFACT, storage_root_id = 3, relative_path = "a\\b.dat",
                                 occurred_at = ny("10:00:00"), observed_checksum = sha("c"),
                                 verified_at = ny("10:00:00"))
  expect_identical(out, list(successor_artifact_id = EVENT, registered = TRUE,
                             verification_id = 7, disposition_id = 3, tags_carried = "tag:pilot",
                             variables_carried = 0, not_carried = character()))
  expect_length(db$sent, 1L)
  expect_match(db$sent[[1]]$sql, "lab.fn_record_artifact_move($1::jsonb)", fixed = TRUE)
  expect_equal(jsonlite::fromJSON(db$sent[[1]]$params[[1]]), list(
    artifact_id = ARTIFACT, storage_root_id = 3L, relative_path = "a\\b.dat", occurred_at = stamp,
    observed_checksum = sha("c"), verified_at = stamp, recorded_by = PERSON))

  db <- stub_client(reply("copy_artifact_id", "copy_id", "null", "[]", '["tag a:b: x", "y"]'))
  expect_warning(out <- db$record_artifact_copy(ARTIFACT, storage_root_id = 3,
                                                relative_path = "b.dat", note = "n"),
                 paste0("Artifact ", ARTIFACT, ": not carried onto artifact ", EVENT,
                        ": tag a:b: x; y"), fixed = TRUE, class = "CarasLabDB_notCarried")
  expect_identical(out, list(copy_artifact_id = EVENT, registered = TRUE,
                             verification_id = NA_real_, copy_id = 3, tags_carried = character(),
                             variables_carried = 0, not_carried = c("tag a:b: x", "y")))
  expect_match(db$sent[[1]]$sql, "lab.fn_record_artifact_copy($1::jsonb)", fixed = TRUE)
  expect_equal(jsonlite::fromJSON(db$sent[[1]]$params[[1]]), list(
    source_artifact_id = ARTIFACT, storage_root_id = 3L, relative_path = "b.dat", note = "n",
    recorded_by = PERSON))
})

test_that("what a client can judge is refused before any call", {
  db <- stub_client()
  move <- function(...) {
    args <- utils::modifyList(list(artifact_id = ARTIFACT, storage_root_id = 1,
                                   relative_path = "x", occurred_at = ny("10:00:00")), list(...))
    do.call(db$record_artifact_move, args)
  }
  for (bad in list(list(artifact_id = "x"), list(artifact_id = NA), list(relative_path = " "),
                   list(storage_root_id = 1.5), list(occurred_at = "2026-07-02 10:00"),
                   list(occurred_at = NA), list(observed_checksum = sha("c")),
                   list(verified_at = ny("10:00:00")))) {
    expect_caras(do.call(move, bad), "invalidValue")
  }
  expect_caras(db$supersede_event("x"), "invalidValue")
  expect_caras(db$supersede_event(NA), "invalidValue")
  expect_caras(db$supersede_event(EVENT, event_overrides = list(occurred_at = "2026-07-02 10:00")),
               "invalidValue")
  expect_caras(db$supersede_event(EVENT, event_overrides = list(supersedes = EVENT)),
               "supersedesNotOverridable")
  expect_caras(db$supersede_artifact(ARTIFACT, overrides = list(supersedes = NULL)),
               "supersedesNotOverridable")
  expect_caras(db$supersede_artifact(ARTIFACT, overrides = list(size_bytes = 1.5)), "invalidValue")
  expect_length(db$sent, 0L)
})

test_that("a column's value goes into the JSON as it would be bound", {
  skip_if_not_installed("bit64")
  big <- bit64::as.integer64("9223372036854775807")
  text <- json_columns(list(
    size_bytes = big, weight_g = 0.1 + 0.2, whole = 2^60, flag = TRUE, notes = c(a = "a\"b\\c"),
    code = factor("v1"), day = as.Date("2026-07-02"), attributes = list(), parameters = list(a = 1),
    environment = json_text('{"x": 1.50}'), at = as.POSIXlt(ny("10:00:00")), a = NULL, b = NA,
    c = NaN, d = character(), e = bit64::as.integer64(NA)))
  expect_identical(text, paste0(
    '{"size_bytes": 9223372036854775807, "weight_g": 0.30000000000000004, ',
    '"whole": ', number_text(2^60), ', "flag": true, "notes": "a\\"b\\\\c", "code": "v1", ',
    '"day": "2026-07-02", "attributes": {}, "parameters": {"a": 1}, "environment": {"x": 1.50}, ',
    '"at": "2026-07-02T14:00:00.000000+00:00", "a": null, "b": null, "c": null, "d": null, ',
    '"e": null}'))
  expect_identical(json_columns(NULL), "{}")
  expect_identical(json_columns(list()), "{}")
  expect_caras(json_columns(list(weight_g = Inf)), "nonFiniteValue")
  expect_caras(json_columns(list(notes = c("a", "b"))), "scalarExpected")
})
