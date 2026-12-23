# expect = on the in-place updates, and the path-prefix searches. The same
# cases as python/tests/test_expect.py.

# The R client has no time without a zone (a POSIXct is an instant): text is
# what it refuses for one.

gerbil <- "meriones_unguiculatus"

# One update method and one row of its own to edit. update(db, value, expect,
# key) writes the column `written`; `held` is another column somebody else
# changes, from held_values[[1]] to held_values[[2]]; `nullable` is NULL on
# the new row.
new_case <- function(table, key, update, written, held, held_values, nullable,
                     nullable_value = NULL, not_found, missing_key, read = NULL) {
  list(table = table, key = key, update = update, written = written, held = held,
       held_values = held_values, nullable = nullable, nullable_value = nullable_value,
       not_found = not_found, missing_key = missing_key, read = read)
}

key_sql <- function(key, start = 1L) {
  paste0(names(key), " = $", seq_along(key) + start - 1L, collapse = " AND ")
}

stored <- function(db, case, column) {
  db$run_query(paste0("SELECT ", column, "::text AS v FROM lab.", case$table, " WHERE ",
                      key_sql(case$key)), case$key)$v[1]
}

# Somebody else's change, made with SQL of its own on another connection.
# (A value of NULL is written in the statement: RPostgreSQL binds none.)
set_column <- function(db, case, column, value) {
  if (is.null(value)) {
    db$run_command(paste0("UPDATE lab.", case$table, " SET ", column, " = NULL WHERE ",
                          key_sql(case$key)), case$key)
  } else {
    db$run_command(paste0("UPDATE lab.", case$table, " SET ", column, " = $1 WHERE ",
                          key_sql(case$key, 2L)), c(list(value), case$key))
  }
}

history <- function(db, case) {
  db$run_query("SELECT count(*)::text AS n FROM lab.row_history WHERE table_name = $1",
               list(case$table))$n
}

first_row <- function(rows, column = NULL, value = NULL) {
  if (!is.null(column)) rows <- rows[rows[[column]] == value, , drop = FALSE]
  testthat::expect_equal(nrow(rows), 1L)
  as.list(rows)
}

nobody <- "00000000-0000-0000-0000-00000000dead"

expect_cases <- function(w) {
  db <- w$db
  list(
    subject = local({
      new_case(
        "subject", list(subject_id = w$subject),
        function(db, v, expect, key = w$subject) {
          db$update_subject(key, notes = v, expect = expect)
        },
        "notes", "sex", list("F", "M"), "strain", "wild-type", "subjectNotFound",
        list(key = uniq("G-")),
        function(db) first_row(db$get_subjects(subject_id = w$subject)))
    }),
    session = local({
      new_case(
        "session", list(session_id = w$session),
        function(db, v, expect, key = w$session) {
          db$update_session(key, notes = v, expect = expect)
        },
        "notes", "label", list("s1", "s1-renamed"), "rig", "rig-B", "sessionNotFound",
        list(key = nobody), function(db) first_row(db$get_sessions(session_id = w$session)))
    }),
    project = local({
      name <- db$get_projects(project_id = w$project)$name
      new_case(
        "project", list(project_id = w$project),
        function(db, v, expect, key = w$project) {
          db$update_project(key, notes = v, expect = expect)
        },
        "notes", "name", list(name, paste(name, "b")), "description", "tonotopy",
        "projectNotFound", list(key = nobody),
        function(db) first_row(db$get_projects(project_id = w$project)))
    }),
    project_member = local({
      db$add_project_member(w$project, w$person)
      new_case(
        "project_member", list(project_id = w$project, person_id = w$person),
        function(db, v, expect, key = w$person) {
          db$update_project_member(w$project, key, role = v, expect = expect)
        },
        "role", "role", list(NULL, "analyst"), NULL, NULL, "projectMemberNotFound",
        list(key = nobody),
        function(db) {
          first_row(db$get_project_members(project_id = w$project), "person_id", w$person)
        })
    }),
    project_artifact = local({
      id <- db$add_project_artifact(w$project, "log", kind = "url",
                                    uri = "https://example.org/a")
      new_case(
        "project_artifact", list(project_artifact_id = id),
        function(db, v, expect, key = id) {
          db$update_project_artifact(key, title = v, expect = expect)
        },
        "title", "uri", list("https://example.org/a", "https://example.org/b"),
        "description", "surgery log", "projectArtifactNotFound", list(key = nobody),
        function(db) {
          first_row(db$get_project_artifacts(project_id = w$project), "project_artifact_id", id)
        })
    }),
    breeder_pair = local({
      pair <- uniq("P")
      db$add_breeder_pair(pair, arrived_on = "2026-07-02")
      new_case(
        "breeder_pair", list(pair_code = pair),
        function(db, v, expect, key = pair) {
          db$update_breeder_pair(key, notes = v, expect = expect)
        },
        "notes", "arrived_on", list(as.Date("2026-07-02"), as.Date("2026-07-03")),
        "retired_on", as.Date("2026-12-01"), "breederPairNotFound", list(key = uniq("P")),
        function(db) first_row(db$get_breeder_pairs(), "pair_code", pair))
    }),
    litter = local({
      litter <- uniq("L-")
      db$add_litter(litter, n_pups = 4)
      new_case(
        "litter", list(litter_id = litter),
        function(db, v, expect, key = litter) db$update_litter(key, notes = v, expect = expect),
        "notes", "n_pups", list(4, 5), "born_on", as.Date("2026-07-04"), "litterNotFound",
        list(key = uniq("L-")),
        function(db) first_row(db$get_litters(), "litter_id", litter))
    }),
    protocol = local({
      code <- uniq("R-")
      db$add_protocol(code, expires_on = "2029-06-01")
      new_case(
        "protocol", list(code = code),
        function(db, v, expect, key = code) db$update_protocol(key, title = v, expect = expect),
        "title", "expires_on", list(as.Date("2029-06-01"), as.Date("2030-06-01")),
        "description", "amended", "protocolNotFound", list(key = uniq("R-")),
        function(db) first_row(db$get_protocols(), "code", code))
    }),
    scan_directory = local({
      id <- db$add_scan_directory(w$root, paste0("rig/", uniq()), "intan", "America/New_York",
                                  60, window_start = "22:00", window_end = "04:00")
      new_case(
        "scan_directory", list(scan_directory_id = id),
        function(db, v, expect, key = id) {
          db$update_scan_directory(key, notes = v, expect = expect)
        },
        "notes", "scan_interval_min", list(60, 1440), "rig", "rig-B", "scanDirectoryNotFound",
        list(key = 2000000000),
        function(db) {
          row <- first_row(db$get_scan_directories(scan_directory_id = id))
          names(row) <- sub("^(window_(start|end))_text$", "\\1", names(row))
          row
        })
    }),
    tag_namespace = local({
      ns <- uniq("ns")
      db$add_tag_namespace(ns, mutability = "mutable", cardinality = "multi",
                           applies_to = c("subject", "event"))
      new_case(
        "tag_namespace", list(namespace = ns),
        function(db, v, expect, key = ns) {
          db$update_tag_namespace(key, description = v, expect = expect)
        },
        "description", "cardinality", list("multi", "single"), NULL, NULL,
        "tagNamespaceNotFound", list(key = uniq("ns")),
        function(db) first_row(db$get_tag_namespaces(), "namespace", ns))
    }),
    variable = local({
      name <- uniq("v")
      db$define_variable(name, value_type = "number", description = "depth")
      new_case(
        "variable", list(name = name),
        function(db, v, expect, key = name) {
          db$update_variable_definition(key, label = v, expect = expect)
        },
        "label", "description", list("depth", "below the pia"), "units", NULL,
        "variableNotFound", list(key = uniq("v")),
        function(db) first_row(db$get_variable_definitions(), "name", name))
    }))
}

# list(column = value), kept when the value is NULL.
one_expect <- function(column, value) stats::setNames(list(value), column)

test_that("expect = writes what it should, and only that", {
  skip_without_db()
  w <- new_world()
  db <- w$db
  other <- connect()
  cases <- expect_cases(w)
  for (name in names(cases)) {
    case <- cases[[name]]
    info <- name

    # An expectation that holds, also of the column written.
    case$update(db, "first", one_expect(case$held, case$held_values[[1]]))
    expect_identical(stored(db, case, case$written), "first", info = info)
    case$update(db, "second", one_expect(case$written, "first"))
    expect_identical(stored(db, case, case$written), "second", info = info)

    # What the getter returns can be expected, column by column and together.
    row <- case$read(db)
    accepted <- character()
    for (column in names(row)) {
      tried <- tryCatch({
        case$update(db, "from the getter", row[column])
        TRUE
      }, CarasLabDB_invalidValue = function(e) FALSE)   # a computed column of a view
      if (tried) {
        accepted <- c(accepted, column)
        row <- case$read(db)
      }
    }
    expect_true(case$held %in% accepted, info = info)
    case$update(db, "all at once", case$read(db)[accepted])
    expect_identical(stored(db, case, case$written), "all at once", info = info)

    # A column changed by another connection stops the write.
    if (case$held != case$written) {
      case$update(db, "loaded", one_expect(case$held, case$held_values[[1]]))
    } else {
      set_column(other, case, case$held, case$held_values[[1]])
    }
    set_column(other, case, case$held, case$held_values[[2]])
    before <- c(stored(db, case, case$written), history(db, case))
    error <- tryCatch(case$update(db, "mine", one_expect(case$held, case$held_values[[1]])),
                      CarasLabDB_rowChanged = function(e) conditionMessage(e))
    expect_true(is.character(error), info = info)
    expect_match(error, case$held, fixed = TRUE, info = info)
    expect_match(error, paste0("\"", stored(db, case, case$held), "\""), fixed = TRUE,
                 info = info)
    expect_match(error, "Nothing was written", fixed = TRUE, info = info)
    expect_identical(c(stored(db, case, case$written), history(db, case)), before, info = info)

    # Expecting NULL where NULL is stored, and where a value is.
    column <- case$nullable %||% case$written
    value <- case$nullable_value %||% "given"
    if (column == case$written) set_column(other, case, column, NULL)
    case$update(db, "a", one_expect(column, NULL))
    if (column != case$written) set_column(other, case, column, value)
    before <- c(stored(db, case, case$written), history(db, case))
    expect_caras(case$update(db, "b", one_expect(column, NA)), "rowChanged")
    expect_identical(c(stored(db, case, case$written), history(db, case)), before, info = info)
    if (column == case$written) value <- "a"
    case$update(db, "c", one_expect(column, value))
    set_column(other, case, column, NULL)
    error <- tryCatch(case$update(db, "d", one_expect(column, value)),
                      CarasLabDB_rowChanged = function(e) conditionMessage(e))
    expect_match(error, paste(column, "holds no value (NULL)"), fixed = TRUE, info = info)

    # An unknown column is refused before anything is sent.
    before <- history(db, case)
    for (bad in list(list(nope = 1), list("notes; DROP TABLE lab.subject" = 1), list(1),
                     "notes")) {
      expect_caras(case$update(db, "x", bad), "invalidValue")
    }
    expect_identical(history(db, case), before, info = info)

    # A key that matches nothing is still not found.
    for (expect in list(one_expect(case$held, case$held_values[[1]]),
                        one_expect(case$written, NA))) {
      expect_caras(case$update(db, "x", expect, key = case$missing_key$key), case$not_found)
    }
  }
})

test_that("times compare to the microsecond, and text is not a time", {
  skip_without_db()
  w <- new_world()
  db <- w$db
  started <- when(10, 0, 123457)
  db$update_session(w$session, started_at = started)
  loaded <- db$get_sessions(session_id = w$session)$started_at
  db$update_session(w$session, rig = "a", expect = list(started_at = loaded))
  utc <- started
  attr(utc, "tzone") <- "UTC"
  db$update_session(w$session, rig = "b", expect = list(started_at = utc))
  expect_caras(db$update_session(w$session, rig = "c",
                                 expect = list(started_at = started + 2e-6)), "rowChanged")
  expect_caras(db$update_session(w$session, rig = "c",
                                 expect = list(started_at = "2026-07-02 10:00:00")),
               "invalidValue")
  expect_identical(w$text("SELECT rig AS v FROM lab.session WHERE session_id = $1",
                          w$session), "b")
})

test_that("numbers, dates and lists compare exactly", {
  skip_without_db()
  w <- new_world()
  db <- w$db
  code <- uniq("R-")
  db$add_protocol(code)
  db$set_protocol_species_limit(code, gerbil, 2000000001)
  for (wrong in c(2000000000, 2000000002)) {
    expect_caras(db$set_protocol_species_limit(code, gerbil, 5,
                                               expect = list(approved_n = wrong)), "rowChanged")
  }
  expect_caras(db$set_protocol_species_limit(code, gerbil, 5,
                                             expect = list(approved_n = 2000000001.4)),
               "invalidValue")
  db$set_protocol_species_limit(code, gerbil, 2000000002,
                                expect = list(approved_n = 2000000001))
  pair <- uniq("P")
  db$add_breeder_pair(pair, arrived_on = "2026-07-02")
  db$update_breeder_pair(pair, notes = "a", expect = list(arrived_on = "2026-07-02"))
  expect_caras(db$update_breeder_pair(pair, notes = "b",
                                      expect = list(arrived_on = "2026-07-01")), "rowChanged")

  ns <- uniq("ns")
  db$add_tag_namespace(ns, mutability = "mutable", cardinality = "multi",
                       applies_to = c("subject", "event"))
  loaded <- first_row(db$get_tag_namespaces(), "namespace", ns)$applies_to
  db$update_tag_namespace(ns, applies_to = c("event", "subject", "session"),
                          expect = list(applies_to = loaded))
  expect_caras(db$update_tag_namespace(ns, description = "x",
                                       expect = list(applies_to = loaded)), "rowChanged")
})

test_that("an approved number can be expected as not there", {
  skip_without_db()
  w <- new_world()
  db <- w$db
  other <- connect()
  code <- uniq("R-")
  db$add_protocol(code)
  limit <- function() {
    rows <- db$run_query(paste0("SELECT approved_n::text AS n, note FROM ",
                                "lab.protocol_species_limit WHERE protocol_code = $1"),
                         list(code))
    paste(rows$n, ifelse(is.na(rows$note), "-", rows$note))
  }
  for (expect in list(list(approved_n = 5), list(note = NULL),
                      list(approved_n = NA, note = "x"))) {
    error <- tryCatch(db$set_protocol_species_limit(code, gerbil, 10, expect = expect),
                      CarasLabDB_rowChanged = function(e) conditionMessage(e))
    expect_match(error, "there is no approved number", fixed = TRUE)
  }
  expect_length(limit(), 0L)
  db$set_protocol_species_limit(code, gerbil, 10, note = "first",
                                expect = list(approved_n = NA))
  # The second person to add the first number.
  error <- tryCatch(other$set_protocol_species_limit(code, gerbil, 20,
                                                     expect = list(approved_n = NA)),
                    CarasLabDB_rowChanged = function(e) conditionMessage(e))
  expect_match(error, "approved_n holds \"10\"", fixed = TRUE)
  expect_identical(limit(), "10 first")
  other$set_protocol_species_limit(code, gerbil, 20,
                                   expect = list(approved_n = 10, note = "first"))
  expect_caras(db$set_protocol_species_limit(code, gerbil, 30, expect = list(approved_n = 10)),
               "rowChanged")
  expect_caras(db$set_protocol_species_limit(code, gerbil, 30, expect = list(nope = 1)),
               "invalidValue")
  db$set_protocol_species_limit(code, gerbil, 30, clear = "note", expect = list(note = "first"))
  expect_identical(limit(), "30 -")
  expect_caras(db$set_protocol_species_limit(code, gerbil, 40, expect = list(note = "first")),
               "rowChanged")
})

test_that("path prefixes find what starts with them", {
  skip_without_db()
  w <- new_world()
  db <- w$db
  paths <- c("p/a%b.dat", "p/a_b.dat", "p/axb.dat", "p/a b.dat", "p/a~b.dat", "p/a~",
             "p/ab.dat", "p/ab.data", "q/ab.dat", "P/ab.dat", "~/z.dat")
  event <- w$recording()
  directory <- db$add_scan_directory(w$root, "scan", "intan", "America/New_York", 60)
  run <- db$run_query(paste0(
    "INSERT INTO lab.scan_run (scan_directory_id, command, mode, tool_version, host) ",
    "VALUES ($1, 'run', 'report', 'test', 'here') RETURNING scan_run_id::text AS id"),
    list(directory))$id
  for (i in seq_along(paths)) {
    db$add_artifact(produced_by_event_id = event, storage_root_id = w$root,
                    relative_path = paths[i], checksum = sha(paste0(w$subject, i)),
                    session_id = w$session)
    db$run_command(paste0(
      "INSERT INTO lab.scan_file (scan_run_id, storage_root_id, relative_path, size_bytes, ",
      "mtime_ns, group_key, status, reason_code, reason) VALUES ($1, $2, $3, 12, 1, 'g', ",
      "'held', 'would_correct', 'a person must look')"), list(run, w$root, paths[i]))
  }
  prefixes <- c("", "p", "p/", "p/a", "p/a%", "p/a_", "p/a ", "p/a~", "p/a~~", "~", "P/",
                "p/\u00e9", "p/a\x7f", "p/a%%", "%", "_", paths,
                substr(paths, 1L, nchar(paths) - 1L), paste0(paths, "x"), paste0(paths, " "),
                paste0(paths, "~"))
  for (prefix in prefixes) {
    want <- sort(paths[startsWith(paths, prefix)], method = "radix")
    got <- db$get_artifacts(storage_root_id = w$root, path_prefix = prefix)$relative_path
    expect_identical(sort(as.character(got), method = "radix"), want, info = prefix)
    got <- db$get_scan_files(storage_root_id = w$root, path_prefix = prefix)$relative_path
    expect_identical(sort(as.character(got), method = "radix"), want, info = prefix)
  }
})
