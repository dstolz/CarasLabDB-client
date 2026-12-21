# record_event without a database: what it sends to lab.fn_record_event.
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

stub_client <- function() {
  Stub <- R6::R6Class(
    "Stub", inherit = CarasLabDB, cloneable = FALSE,
    public = list(
      sent = list(),
      initialize = function() self$current_person_id <- PERSON),
    private = list(
      fetch = function(sql, params = NULL) {
        self$sent[[length(self$sent) + 1L]] <- list(sql = sql, params = params)
        data.frame(answer = ANSWER, stringsAsFactors = FALSE)
      }))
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
