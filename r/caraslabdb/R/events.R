# Events: the append-only log, its corrections, retraction and the integrity
# report. Methods of CarasLabDB; see client.R.

OUTPUT_COLUMNS <- c("artifact_id", "storage_root_id", "relative_path", "checksum",
                    "checksum_algo", "size_bytes", "role", "format", "subject_id",
                    "session_id", "attributes")

# A list of named lists from what a caller gave for inputs / outputs: a list
# of named lists, one named list, or a data frame (one row each).
as_records <- function(x, what) {
  if (is.null(x) || length(x) == 0L) return(list())
  if (is.data.frame(x)) {
    return(lapply(seq_len(nrow(x)), function(i) {
      row <- lapply(x, function(column) column[[i]])
      row[vapply(row, is_provided, logical(1))]
    }))
  }
  if (!is.list(x)) invalid(what, " must be a list of named lists.")
  if (!is.null(names(x)) && all(names(x) != "")) return(list(x))    # one record
  for (item in x) {
    if (!is.list(item)) invalid(what, " must be a list of named lists.")
  }
  unname(x)
}

is_digest <- function(text) grepl("^[0-9a-f]{32,128}$", text)

# The overrides of a correction: a list of column names and values, each value
# held to the column's kind. Whether a name is a column of the table is the
# database's to say. NULL and NA stay: they set the column to NULL.
overrides_of <- function(values, what) {
  if ("supersedes" %in% names(values) && what != "detail_overrides") {   # there it is no column
    caras_stop("supersedesNotOverridable",
               "supersedes is set by this method and cannot be overridden.")
  }
  each_named(values, what)
  out <- list()
  for (name in names(values)) {
    check_identifier(name, paste("A name in", what))
    out <- put(out, name, column_value(name, values[[name]], what))
  }
  out
}

# ---------------------------------------------------------------------------
# Private: the one write path of every event
# ---------------------------------------------------------------------------

# The lab.event insert list shared by all event types.
CarasLabDB$set("private", "event_base", function(
    event_type, occurred_at, event_id = NULL, subject_id = NULL, session_id = NULL,
    notes = NULL, attributes = NULL, recorded_by = NULL, recorded_at = NULL,
    supersedes = NULL) {
  base <- list(event_type = event_type)
  base <- set_if(base, "event_id", check_uuid(event_id, "event_id"))
  base$occurred_at <- required(as_time(occurred_at, "occurred_at"), "occurred_at")
  base <- set_if(base, "subject_id", as_text(subject_id, "subject_id"))
  base <- set_if(base, "session_id", check_uuid(session_id, "session_id"))
  base <- set_if(base, "notes", as_text(notes, "notes"))
  base <- set_if(base, "attributes", attributes)
  base <- set_if(base, "supersedes", check_uuid(supersedes, "supersedes"))
  base <- set_if(base, "recorded_by", private$by(recorded_by, "recorded_by"))
  base <- set_if(base, "recorded_at", as_time(recorded_at, "recorded_at"))
  base
})

# Insert the base event and its detail row in one transaction.
#
# When BASE sets supersedes the new event is a correction, and it takes over
# the superseded event's input edges (unless carry_inputs is FALSE), files and
# tags in the same transaction (supersede_event_row).
CarasLabDB$set("private", "insert_event", function(base, table, detail, carry_inputs = TRUE) {
  old <- base$supersedes
  if (is_provided(old)) {
    base <- base[names(base) != "supersedes"]
    return(private$supersede_event_row(old, base, detail, carry_columns = FALSE,
                                       carry_inputs = carry_inputs))
  }
  private$transact(function() private$insert_event_rows(base, table, detail))
})

# A new event and its detail row. Run only inside a transaction.
CarasLabDB$set("private", "insert_event_rows", function(base, table, detail) {
  event_id <- private$insert_returning("event", base, "event_id")
  detail <- put(detail, "event_id", event_id)
  detail <- put(detail, "event_type", base$event_type)
  private$insert(table, detail)
  event_id
})

# lab.fn_supersede_event: the one write path of an event's correction. With
# carry_columns EVENT and DETAIL are changes to the old event's columns, else
# the whole new record. What the correction takes over is the function's to
# know. Returns the new event_id.
CarasLabDB$set("private", "supersede_event_row", function(old_id, event, detail, carry_columns,
                                                          carry_inputs) {
  bound <- binder()
  arguments <- paste0(
    bound$text(old_id, "::uuid"), ", ", bound$text(json_columns(event), "::jsonb"), ", ",
    bound$text(json_columns(detail), "::jsonb"), ", ", bound$add(carry_columns), ", ",
    bound$add(flag_or(carry_inputs, "carry_inputs", TRUE)), ", ",
    bound$text(private$by(NULL), "::uuid"))
  private$transact(function() {
    answer <- private$answer("fn_supersede_event", arguments, bound)
    warn_retired("event", old_id, answer$event_id, answer$retired_tags)
    for (file in answer$artifacts) {
      warn_retired("artifact", file$old_artifact_id, file$artifact_id, file$retired_tags)
    }
    answer$event_id
  })
})

# Say which current tags of a corrected row are not on its successor: the
# retired ones, which cannot be assigned.
warn_retired <- function(kind, old_id, new_id, retired) {
  if (!length(retired)) return(invisible(NULL))
  caras_warn("retiredTagsNotCarried", kind, " ", new_id, " supersedes ", old_id,
             ", whose retired tag(s) ", paste(unlist(retired), collapse = ", "),
             " were not carried forward (a retired tag cannot be assigned); ",
             "lab.fn_check_integrity() reports this as tag_not_carried_forward.")
}

# ---------------------------------------------------------------------------
# Event inserts, one per event type
#
# Common to every add_*_event method: occurred_at (required, a POSIXct),
# event_id (a uuid the caller minted; default: generated by the database),
# subject_id, session_id, notes, attributes (a named list or json_text()),
# recorded_by (default: the current person), recorded_at and supersedes.
#
# supersedes = old_event_id makes the event a correction of that one. It
# then takes over the old event's provenance in the same transaction, as
# supersede_event does: the input edges are copied (carry_inputs = FALSE
# copies none), every active artifact the old event produced is re-pointed
# at this event and filed under its subject and session, and the current
# tags are carried forward. Each returns the event_id.
# ---------------------------------------------------------------------------

CarasLabDB$set("public", "add_birth_event", function(
    occurred_at, event_id = NULL, subject_id = NULL, session_id = NULL, notes = NULL,
    attributes = NULL, recorded_by = NULL, recorded_at = NULL, supersedes = NULL,
    carry_inputs = TRUE, dam_subject_id = NULL, sire_subject_id = NULL, litter_id = NULL,
    birth_weight_g = NULL) {
  base <- private$event_base("birth", occurred_at, event_id, subject_id, session_id, notes,
                             attributes, recorded_by, recorded_at, supersedes)
  detail <- list()
  detail <- set_if(detail, "dam_subject_id", as_text(dam_subject_id, "dam_subject_id"))
  detail <- set_if(detail, "sire_subject_id", as_text(sire_subject_id, "sire_subject_id"))
  detail <- set_if(detail, "litter_id", as_text(litter_id, "litter_id"))
  detail <- set_if(detail, "birth_weight_g", as_number(birth_weight_g, "birth_weight_g"))
  private$insert_event(base, "birth_event", detail, carry_inputs)
})

# hemisphere is "L", "R" or "bilateral".
CarasLabDB$set("public", "add_surgery_event", function(
    occurred_at, event_id = NULL, subject_id = NULL, session_id = NULL, notes = NULL,
    attributes = NULL, recorded_by = NULL, recorded_at = NULL, supersedes = NULL,
    carry_inputs = TRUE, procedure = NULL, surgeon_id = NULL, anesthesia = NULL,
    target_region = NULL, hemisphere = NULL, stereotax_ap_mm = NULL, stereotax_ml_mm = NULL,
    stereotax_dv_mm = NULL, probe_id = NULL, outcome = NULL) {
  check_member(hemisphere, c("L", "R", "bilateral"), "hemisphere")
  base <- private$event_base("surgery", occurred_at, event_id, subject_id, session_id, notes,
                             attributes, recorded_by, recorded_at, supersedes)
  detail <- list()
  detail <- set_if(detail, "procedure", as_text(procedure, "procedure"))
  detail <- set_if(detail, "surgeon_id", check_uuid(surgeon_id, "surgeon_id"))
  detail <- set_if(detail, "anesthesia", as_text(anesthesia, "anesthesia"))
  detail <- set_if(detail, "target_region", as_text(target_region, "target_region"))
  detail <- set_if(detail, "hemisphere", as_text(hemisphere, "hemisphere"))
  detail <- set_if(detail, "stereotax_ap_mm", as_number(stereotax_ap_mm, "stereotax_ap_mm"))
  detail <- set_if(detail, "stereotax_ml_mm", as_number(stereotax_ml_mm, "stereotax_ml_mm"))
  detail <- set_if(detail, "stereotax_dv_mm", as_number(stereotax_dv_mm, "stereotax_dv_mm"))
  detail <- set_if(detail, "probe_id", check_uuid(probe_id, "probe_id"))
  detail <- set_if(detail, "outcome", as_text(outcome, "outcome"))
  private$insert_event(base, "surgery_event", detail, carry_inputs)
})

# A recording event must reference a session: the database rejects the
# insert without session_id. modality is "ephys", "video", "behavior" or
# "multimodal"; hardware_config is a named list or json_text().
CarasLabDB$set("public", "add_recording_event", function(
    occurred_at, event_id = NULL, subject_id = NULL, session_id = NULL, notes = NULL,
    attributes = NULL, recorded_by = NULL, recorded_at = NULL, supersedes = NULL,
    carry_inputs = TRUE, acquisition_system_code = NULL, probe_id = NULL, modality = NULL,
    sample_rate_hz = NULL, n_channels = NULL, duration_s = NULL, stimulus_protocol = NULL,
    hardware_config = NULL) {
  check_member(modality, c("ephys", "video", "behavior", "multimodal"), "modality")
  base <- private$event_base("recording", occurred_at, event_id, subject_id, session_id, notes,
                             attributes, recorded_by, recorded_at, supersedes)
  detail <- list()
  detail <- set_if(detail, "acquisition_system_code",
                   as_text(acquisition_system_code, "acquisition_system_code"))
  detail <- set_if(detail, "probe_id", check_uuid(probe_id, "probe_id"))
  detail <- set_if(detail, "modality", as_text(modality, "modality"))
  detail <- set_if(detail, "sample_rate_hz", as_number(sample_rate_hz, "sample_rate_hz"))
  detail <- set_if(detail, "n_channels", as_integer(n_channels, "n_channels"))
  detail <- set_if(detail, "duration_s", as_number(duration_s, "duration_s"))
  detail <- set_if(detail, "stimulus_protocol", as_text(stimulus_protocol, "stimulus_protocol"))
  detail <- set_if(detail, "hardware_config", hardware_config)
  private$insert_event(base, "recording_event", detail, carry_inputs)
})

CarasLabDB$set("public", "add_behavior_event", function(
    occurred_at, event_id = NULL, subject_id = NULL, session_id = NULL, notes = NULL,
    attributes = NULL, recorded_by = NULL, recorded_at = NULL, supersedes = NULL,
    carry_inputs = TRUE, task = NULL, paradigm = NULL, stage = NULL, trials_completed = NULL,
    performance = NULL, reward = NULL) {
  base <- private$event_base("behavior", occurred_at, event_id, subject_id, session_id, notes,
                             attributes, recorded_by, recorded_at, supersedes)
  detail <- list()
  detail <- set_if(detail, "task", as_text(task, "task"))
  detail <- set_if(detail, "paradigm", as_text(paradigm, "paradigm"))
  detail <- set_if(detail, "stage", as_text(stage, "stage"))
  detail <- set_if(detail, "trials_completed", as_integer(trials_completed, "trials_completed"))
  detail <- set_if(detail, "performance", as_number(performance, "performance"))
  detail <- set_if(detail, "reward", as_text(reward, "reward"))
  private$insert_event(base, "behavior_event", detail, carry_inputs)
})

# measure says what was measured ('weight', 'health_check',
# 'water_restriction', ...) and is required.
CarasLabDB$set("public", "add_husbandry_event", function(
    occurred_at, measure, event_id = NULL, subject_id = NULL, session_id = NULL, notes = NULL,
    attributes = NULL, recorded_by = NULL, recorded_at = NULL, supersedes = NULL,
    carry_inputs = TRUE, weight_g = NULL, water_ml = NULL, health_status = NULL) {
  base <- private$event_base("husbandry", occurred_at, event_id, subject_id, session_id, notes,
                             attributes, recorded_by, recorded_at, supersedes)
  detail <- list(measure = required(as_text(measure, "measure"), "measure"))
  detail <- set_if(detail, "weight_g", as_number(weight_g, "weight_g"))
  detail <- set_if(detail, "water_ml", as_number(water_ml, "water_ml"))
  detail <- set_if(detail, "health_status", as_text(health_status, "health_status"))
  private$insert_event(base, "husbandry_event", detail, carry_inputs)
})

CarasLabDB$set("public", "add_endpoint_event", function(
    occurred_at, event_id = NULL, subject_id = NULL, session_id = NULL, notes = NULL,
    attributes = NULL, recorded_by = NULL, recorded_at = NULL, supersedes = NULL,
    carry_inputs = TRUE, method = NULL, perfusion_fixative = NULL, tissue_collected = NULL,
    disposition = NULL) {
  base <- private$event_base("endpoint", occurred_at, event_id, subject_id, session_id, notes,
                             attributes, recorded_by, recorded_at, supersedes)
  detail <- list()
  detail <- set_if(detail, "method", as_text(method, "method"))
  detail <- set_if(detail, "perfusion_fixative",
                   as_text(perfusion_fixative, "perfusion_fixative"))
  detail <- set_if(detail, "tissue_collected", as_flag(tissue_collected, "tissue_collected"))
  detail <- set_if(detail, "disposition", as_text(disposition, "disposition"))
  private$insert_event(base, "endpoint_event", detail, carry_inputs)
})

CarasLabDB$set("public", "add_histology_event", function(
    occurred_at, event_id = NULL, subject_id = NULL, session_id = NULL, notes = NULL,
    attributes = NULL, recorded_by = NULL, recorded_at = NULL, supersedes = NULL,
    carry_inputs = TRUE, technique = NULL, target_region = NULL, stain = NULL,
    microscope = NULL) {
  base <- private$event_base("histology", occurred_at, event_id, subject_id, session_id, notes,
                             attributes, recorded_by, recorded_at, supersedes)
  detail <- list()
  detail <- set_if(detail, "technique", as_text(technique, "technique"))
  detail <- set_if(detail, "target_region", as_text(target_region, "target_region"))
  detail <- set_if(detail, "stain", as_text(stain, "stain"))
  detail <- set_if(detail, "microscope", as_text(microscope, "microscope"))
  private$insert_event(base, "histology_event", detail, carry_inputs)
})

# To wire inputs (which artifacts the run consumed) call add_event_input
# afterwards; to register outputs call add_artifact with produced_by_event_id
# set to the returned id. parameters and environment are a named list or
# json_text(); status is "running", "succeeded" or "failed".
CarasLabDB$set("public", "add_analysis_event", function(
    occurred_at, event_id = NULL, subject_id = NULL, session_id = NULL, notes = NULL,
    attributes = NULL, recorded_by = NULL, recorded_at = NULL, supersedes = NULL,
    carry_inputs = TRUE, pipeline_id = NULL, pipeline_name = NULL, code_version = NULL,
    parameters = NULL, environment = NULL, started_at = NULL, finished_at = NULL,
    status = NULL) {
  check_member(status, c("running", "succeeded", "failed"), "status")
  base <- private$event_base("analysis", occurred_at, event_id, subject_id, session_id, notes,
                             attributes, recorded_by, recorded_at, supersedes)
  detail <- list()
  detail <- set_if(detail, "pipeline_id", check_uuid(pipeline_id, "pipeline_id"))
  detail <- set_if(detail, "pipeline_name", as_text(pipeline_name, "pipeline_name"))
  detail <- set_if(detail, "code_version", as_text(code_version, "code_version"))
  detail <- set_if(detail, "parameters", parameters)
  detail <- set_if(detail, "environment", environment)
  detail <- set_if(detail, "started_at", as_time(started_at, "started_at"))
  detail <- set_if(detail, "finished_at", as_time(finished_at, "finished_at"))
  detail <- set_if(detail, "status", as_text(status, "status"))
  private$insert_event(base, "analysis_event", detail, carry_inputs)
})

# Record one sheet of husbandry readings, one event per row, all or none.
#
#   sheet <- data.frame(subject_id = c("SUBJ-ID-0421", "SUBJ-ID-0422", "SUBJ-ID-0423"),
#                       weight_g = c(71.9, NA, 68.2))
#   ids <- db$add_husbandry_batch(sheet, occurred_at = Sys.time())
#
# ROWS is a data frame with a column subject_id and any of weight_g (grams,
# > 0), water_ml (millilitres, >= 0), health_status (text) and notes (text,
# stored on that row's event); NA and blank text mean "no value", and other
# columns are ignored. One husbandry event is written for every row that has
# at least one of those four values; a row with none is skipped.
#
# Everything is validated before anything is written, and the events are
# inserted in one transaction, so a failure on any row -- a subject_id that
# does not exist, say -- leaves none of them behind. Returns the new event
# ids, one per row, NA for a skipped row.
#
# event_ids makes the sheet safe to send again when the answer to it was
# lost: one uuid per row, in row order, minted by the caller and kept with
# the sheet. A row with a value needs its id; that of a skipped row may be NA
# and is not used. Each event is then written through lab.fn_record_event
# under its id and a digest of all that is recorded. The same sheet sent
# again (the same event_ids, values, occurred_at, measure, notes and
# recorded_by: give occurred_at, whose default is another time at each call)
# writes nothing and returns the same ids. Another sheet under those ids -- a
# value changed, a row more or a row less -- is refused with nothing written
# (CarasLabDB_idConflict): correct a stored reading with supersede_event, and
# send new readings under ids of their own.
CarasLabDB$set("public", "add_husbandry_batch", function(
    rows, occurred_at = NULL, measure = "weight", notes = NULL, recorded_by = NULL,
    event_ids = NULL) {
  if (!is.data.frame(rows)) invalid("rows must be a data frame.")
  value_columns <- c("weight_g", "water_ml", "health_status", "notes")
  if (!("subject_id" %in% names(rows))) invalid("rows need a subject_id column.")
  if (!any(value_columns %in% names(rows))) {
    invalid("rows need at least one of the columns ", paste(value_columns, collapse = ", "), ".")
  }
  measure <- as_text(measure, "measure")
  if (is.null(measure) || !nzchar(trimws(measure))) invalid("measure must not be blank.")
  occurred_at <- as_time(occurred_at %||% Sys.time(), "occurred_at")
  if (is.null(occurred_at)) invalid("occurred_at must be a date and time, not NA.")

  count <- nrow(rows)
  text_column <- function(name) {
    if (!(name %in% names(rows))) return(rep(NA_character_, count))
    column <- rows[[name]]
    if (is.factor(column)) column <- as.character(column)
    if (all(is.na(column))) return(rep(NA_character_, count))
    if (!is.character(column)) invalid("rows$", name, " must hold text.")
    column[!is.na(column) & !nzchar(trimws(column))] <- NA_character_
    column
  }
  number_column <- function(name) {
    if (!(name %in% names(rows))) return(rep(NA_real_, count))
    column <- rows[[name]]
    if (all(is.na(column))) return(rep(NA_real_, count))
    if (!is.numeric(column)) {
      invalid("rows$", name, " must be a numeric column (NA where there is no value).")
    }
    as.numeric(column)
  }
  refuse <- function(bad, problem) {
    if (any(bad)) {
      invalid("Row(s) ", paste(which(bad), collapse = ", "), " of rows ", problem,
              ". Nothing was written.")
    }
  }
  subject <- text_column("subject_id")
  weight <- number_column("weight_g")
  water <- number_column("water_ml")
  health <- text_column("health_status")
  note <- text_column("notes")
  has_value <- !is.na(weight) | !is.na(water) | !is.na(health) | !is.na(note)
  refuse(has_value & is.na(subject), "have a value but no subject_id")
  refuse(!is.na(weight) & !(is.finite(weight) & weight > 0),
         "have a weight_g that is not a positive number")
  refuse(!is.na(water) & !(is.finite(water) & water >= 0),
         "have a water_ml that is not zero or a positive number")

  ids <- rep(NA_character_, count)
  to_write <- which(has_value)
  given <- NULL
  if (!is.null(event_ids)) {
    given <- vapply(seq_along(event_ids), function(i) {
      check_uuid(event_ids[[i]], "event_ids") %||% NA_character_
    }, character(1))
    if (length(given) != count) {
      invalid("event_ids has ", length(given), " ids for ", count, " rows: ",
              "give one per row, in row order. Nothing was written.")
    }
    refuse(has_value & is.na(given), "have a value but no id in event_ids")
    if (anyDuplicated(given[!is.na(given)])) {
      invalid("event_ids names an id more than once. Nothing was written.")
    }
  }
  if (!length(to_write) && all(is.na(given))) return(ids)
  by <- private$by(recorded_by, "recorded_by")
  default_note <- as_text(notes, "notes")
  if (!is.null(given)) {
    sheet <- lapply(to_write, function(i) {
      detail <- list(measure = measure)
      detail <- set_if(detail, "weight_g", weight[i])
      detail <- set_if(detail, "water_ml", water[i])
      detail <- set_if(detail, "health_status", health[i])
      list(row = i, subject_id = subject[i],
           notes = if (is.na(note[i])) default_note else note[i], detail = detail)
    })
    private$transact(function() private$record_sheet(sheet, given, occurred_at, by))
    ids[to_write] <- given[to_write]
    return(ids)
  }
  private$transact(function() {
    for (i in to_write) {
      base <- list(event_type = "husbandry", occurred_at = occurred_at,
                   subject_id = subject[i])
      base <- set_if(base, "notes", if (is.na(note[i])) default_note else note[i])
      base <- set_if(base, "recorded_by", by)
      detail <- list(measure = measure)
      detail <- set_if(detail, "weight_g", weight[i])
      detail <- set_if(detail, "water_ml", water[i])
      detail <- set_if(detail, "health_status", health[i])
      ids[i] <<- private$insert_event_rows(base, "husbandry_event", detail)
    }
  })
  ids
})

# The events of add_husbandry_batch(event_ids = ). Run only inside transact.
# SHEET has a list(row, subject_id, notes, detail) for every row to write,
# GIVEN the id of every row of the sheet (NA: none). A sheet is stored whole
# or not at all, so when some of its ids are events already and others are not
# (or the id of a row that has no value is one) it is not the sheet that was
# sent before.
CarasLabDB$set("private", "record_sheet", function(sheet, given, occurred_at, by) {
  rows <- vapply(sheet, function(item) item$row, integer(1))
  existing <- vapply(sheet, function(item) {
    id <- given[item$row]
    # The digest is of everything recorded, the time as its instant.
    text <- json_encode(list(event_id = id, occurred_at = occurred_at,
                             subject_id = item$subject_id, recorded_by = by,
                             notes = item$notes, detail = item$detail))
    digest <- digest::digest(enc2utf8(text), algo = "sha256", serialize = FALSE)
    answer <- self$record_event("husbandry", event_id = id, digest = digest,
                                occurred_at = occurred_at, subject_id = item$subject_id,
                                notes = item$notes, recorded_by = by, detail = item$detail)
    answer$outcome == "existing"
  }, logical(1))
  # After the rows are sent: each waited for another sender of its id.
  blank <- setdiff(which(!is.na(given)), rows)
  emptied <- integer()
  if (length(blank)) {
    bound <- binder()
    sql <- paste0("SELECT event_id::text AS event_id FROM ", private$t("event"),
                  " WHERE event_id = ANY(", bound$text(array_literal(given[blank]), "::uuid[]"), ")")
    emptied <- blank[given[blank] %in% private$fetch(sql, bound$values())$event_id]
  }
  if (length(emptied) || (any(existing) && !all(existing))) {
    listed <- function(which_rows) paste(sort(which_rows), collapse = ", ")
    what <- if (length(emptied)) {
      paste0("row(s) ", listed(emptied), " have no value, but their ids are events")
    } else {
      paste0("row(s) ", listed(rows[existing]), " are recorded and row(s) ",
             listed(rows[!existing]), " are not")
    }
    caras_stop("idConflict", "Another sheet is in the database under these event_ids: ", what,
               ". Nothing was written. Send new readings under ids of their own.")
  }
  invisible(NULL)
})

# ---------------------------------------------------------------------------
# Corrections
# ---------------------------------------------------------------------------

# Correct an event by inserting a superseding copy; returns the new event_id.
#
#   new <- db$supersede_event(old)                                # exact re-log
#   new <- db$supersede_event(old, notes = "corrected weight")
#   new <- db$supersede_event(old, detail_overrides = list(weight_g = 71.9))
#   new <- db$supersede_event(old, event_overrides = list(session_id = sid))
#   new <- db$supersede_event(old, detail_overrides = list(water_ml = NA))  # clear
#
# The schema is append-only: to "edit" an event a new event of the same type
# is inserted whose supersedes column points at the row it replaces, and the
# event_active view then hides the old row. The names of event_overrides /
# detail_overrides are column names of lab.event / the detail table; a value
# of NULL or NA sets the column to NULL. Every column not overridden is
# carried forward exactly as stored: the database copies it
# (lab.fn_supersede_event), so numbers keep their digits and timestamps their
# instant and microseconds. recorded_by is the current person; recorded_at is
# regenerated and recorded_login is stamped by the database. A name that is
# not a column of the table is CarasLabDB_invalidValue.
#
# In the same transaction the correction takes over the event's provenance:
# its event_input edges are copied (carry_inputs = FALSE copies none: declare
# the right ones with add_event_input), every active artifact it produced is
# superseded by a copy produced by the new event and filed under its subject
# and session, and the current tags of the event and of each re-pointed
# artifact are copied (retired tags are skipped with a warning). The current
# variables are copied by the database itself.
CarasLabDB$set("public", "supersede_event", function(
    old_event_id, occurred_at = NULL, notes = NULL, event_overrides = list(),
    detail_overrides = list(), carry_inputs = TRUE) {
  event_overrides <- overrides_of(event_overrides, "event_overrides")
  detail_overrides <- overrides_of(detail_overrides, "detail_overrides")
  old_id <- required(check_uuid(old_event_id, "old_event_id"), "old_event_id")
  event <- set_if(list(), "occurred_at", as_time(occurred_at, "occurred_at"))
  event <- set_if(event, "notes", as_text(notes, "notes"))
  for (name in names(event_overrides)) event <- put(event, name, event_overrides[[name]])
  private$supersede_event_row(old_id, event, detail_overrides, carry_columns = TRUE,
                              carry_inputs = carry_inputs)
})

# ---------------------------------------------------------------------------
# A record that is safe to send twice
# ---------------------------------------------------------------------------

# The errors the server's write functions (lab.fn_record_event,
# fn_supersede_event, fn_supersede_artifact, fn_record_artifact_move and
# fn_record_artifact_copy) raise themselves, SQLSTATE CLB01 and following, as
# this client's, with the database's reason and detail in the message; any
# other error is passed on as it is. A recent RPostgres gives the SQLSTATE in
# the condition's class (RPostgres_error_CLB01) and one fact per line in the
# message ("SQLSTATE: ", "Detail: "). An older one, and RPostgreSQL, give only
# the server's text ("ERROR:  <reason>", "DETAIL:  ") after words of their own
# ("Failed to fetch row : ", "RPosgreSQL error: could not Retrieve the
# result : "): there the errors are told apart by how the reason begins, which
# the functions write for these errors only (docs/architecture.md section 5).
# Only the driver's own words are taken off, so that a reason begins where
# the server's does: one that quotes such words from a value is not taken for
# another.
record_event_failure <- function(error) {
  refusal <- server_refusal(error)
  if (is.null(refusal)) stop(error)
  caras_stop(refusal$identifier, refusal$message)
}

# The one refusal that a plain statement can meet as well as a function
# (SQLSTATE CLB11: colony records are entered in the master log until
# cut-over), named; for any other error this returns, and the caller's
# handler lets the error go on. private$named calls it for every statement.
colony_refusal <- function(error) {
  # (A message this cannot read, of bytes in no encoding, is no such refusal.)
  refusal <- tryCatch(server_refusal(error), error = function(e) NULL)
  if (identical(refusal$identifier, "colonyInMasterLog")) {
    caras_stop(refusal$identifier, refusal$message)
  }
  invisible(NULL)
}

# ERROR as one of the server's own refusals, a list of its identifier and
# message; NULL when it is none of them.
server_refusal <- function(error) {
  lines <- strsplit(conditionMessage(error), "\n", fixed = TRUE)[[1]]
  reason <- sub("^(Failed to [a-z ]+|RPost?greSQL error: could not [A-Za-z ]+): +", "", lines[1])
  reason <- sub("^ERROR: +", "", reason)
  starts <- c(CLB01 = "^event [0-9a-f-]{36} is in the database already as a different record",
              CLB02 = "^the record cannot be stored: ",
              CLB04 = "^outputs\\[[0-9]+\\]: no active row describes the file ",
              CLB05 = "^no event with id ",
              CLB06 = "^no (active )?artifact with id ",
              CLB07 = "^the file at ",
              CLB08 = "^the file is recorded as gone: ",
              CLB09 = "^no detail row for event ",
              CLB10 = "^entry [0-9a-f-]{36} has been withdrawn, so ",
              CLB11 = "^colony records are entered in the master log until cut-over: ",
              CLB14 = paste0("^the work is recorded already as event [0-9a-f-]{36}, and this ",
                             "record cannot join it: "))
  state <- sub("^RPostgres_error_", "", grep("^RPostgres_error_[0-9A-Z]{5}$", class(error), value = TRUE))
  if (!length(state)) state <- names(starts)[vapply(starts, grepl, logical(1), x = reason)]
  identifier <- c(CLB01 = "idConflict", CLB02 = "invalidValue", CLB04 = "fileWithdrawn",
                  CLB05 = "eventNotFound", CLB06 = "artifactNotFound", CLB07 = "checksumMismatch",
                  CLB08 = "fileRecordedGone", CLB09 = "detailNotFound",
                  CLB10 = "entryWithdrawn", CLB11 = "colonyInMasterLog",
                  CLB14 = "workConflict")[state[1]]
  if (is.na(identifier)) return(NULL)
  detail <- grep("^(\\S )?(DETAIL|Detail): ", lines, value = TRUE)
  if (length(detail)) reason <- paste(reason, sub("^(\\S )?(DETAIL|Detail): +", "", detail[1]))
  # Of these the HINT says what a person does instead: it is kept.
  if (state[1] %in% c("CLB10", "CLB11", "CLB14")) {
    hint <- grep("^(\\S )?(HINT|Hint): ", lines, value = TRUE)
    if (length(hint)) reason <- paste(reason, sub("^(\\S )?(HINT|Hint): +", "", hint[1]))
  }
  list(identifier = unname(identifier), message = trimws(reason))
}

# Write an event, its input edges and its output files once, as one transaction.
#
#   out <- db$record_event(
#     "analysis", event_id = eid, digest = d, occurred_at = t, session_id = sid,
#     detail = list(pipeline_name = "my_toolbox/signals", code_version = "c677202",
#                   parameters = json_text(options_json), status = "succeeded"),
#     inputs = list(list(artifact_id = raw_id, role = "raw")),
#     outputs = list(list(artifact_id = aid, storage_root_id = 1,
#                         relative_path = "SUBJ-ID-0421/s1/s1_extract.mat",
#                         checksum = sha256_hex, size_bytes = n, role = "lfp")))
#
# For a client that records work while the database may be out of reach: it
# mints the event's id (and its files' ids) itself and sends the record when
# it can, possibly more than once. This method checks its arguments and
# makes one call of lab.fn_record_event, which holds the rules
# (docs/architecture.md section 5):
#   * An event with id event_id whose digest is this one is this same
#     record, sent before: nothing is written (outcome "existing"), and what
#     that send left out is reported again (skipped_inputs,
#     skipped_replaces). One with another digest is a different record under
#     that id: CarasLabDB_idConflict.
#   * An output file already registered with exactly those bytes at that
#     path is not registered again ("unchanged"). A file whose rows are all
#     withdrawn is refused (CarasLabDB_fileWithdrawn).
#   * A record the database finds not valid is CarasLabDB_invalidValue, with
#     the database's reasons in the message.
#   * An input artifact the database does not have is an error, or with
#     missing_inputs = "skip" it is left out and listed in skipped_inputs, to
#     be added later with add_event_input(..., if_exists = "skip").
#   * With work_key, the name of the work itself as whatever did the work
#     gives it (the same from every program that records that work; 1 to 200
#     printable ASCII characters without a space, compared exactly): when
#     another record of that work, under an id of its own, is an event of
#     this type already, this one is a second record of the same work.
#     Nothing is written, the outcome is "same_work" and event_id is that
#     event's version in force; output_ids has NA for a file no active row
#     describes (the first record did not name it), and skipped_inputs and
#     skipped_replaces say what this record names that the event does not
#     have, so that it can be added to that event. The two records are not
#     compared and the first stands, except that a retracted event, or a
#     session_id or subject_id that is not the event's, is
#     CarasLabDB_workConflict, nothing written.
# Any other database error reaches the caller as the driver's error.
# Nothing is written unless everything is.
#
# event_type is "analysis", "recording", "behavior" or "husbandry"; detail
# holds that type's detail columns (record_event_columns). digest is the
# caller's digest of what it records, 32 to 128 hexadecimal digits. inputs
# are named lists with artifact_id and optionally role; outputs are named
# lists with storage_root_id, relative_path and checksum, and optionally
# artifact_id, checksum_algo, size_bytes, role, format, subject_id,
# session_id, attributes and replaces. Any other name is an error: names
# become column names.
#
# Returns a list: event_id, outcome ("inserted", "existing", or with work_key
# "same_work"), output_ids (one per output: the row that now describes that
# file; NA if none), unchanged (one logical per output), skipped_inputs,
# skipped_replaces.
CarasLabDB$set("public", "record_event", function(
    event_type, event_id, digest, occurred_at, subject_id = NULL, session_id = NULL,
    notes = NULL, attributes = NULL, recorded_by = NULL, recorded_at = NULL,
    detail = list(), inputs = list(), outputs = list(), missing_inputs = "error",
    work_key = NULL) {
  columns <- record_event_columns(event_type)
  if (!is.character(missing_inputs) || length(missing_inputs) != 1L ||
        !(missing_inputs %in% c("error", "skip"))) {
    invalid("missing_inputs must be one of: error, skip.")
  }
  # As lab.fn_record_event and lab.event's CHECK hold it: compared byte for
  # byte, so only characters that have one spelling (useBytes: a character
  # outside ASCII is never taken for one inside it).
  work_key <- as_text(work_key, "work_key")
  if (!is.null(work_key) && !grepl("^[\\x21-\\x7e]{1,200}$", work_key, perl = TRUE, useBytes = TRUE)) {
    invalid("work_key must be 1 to 200 printable ASCII characters without a space (got '",
            work_key, "').")
  }
  event_id <- check_uuid(event_id, "event_id")
  if (is.null(event_id)) invalid("event_id is required: the caller mints the event's id.")
  cleaned <- if (is.character(digest) && length(digest) == 1L && !is.na(digest)) {
    tolower(trimws(as.character(digest)))
  } else {
    ""
  }
  if (!is_digest(cleaned)) {
    invalid("digest must be 32 to 128 hexadecimal digits (got '",
            paste(format(digest), collapse = ", "), "').")
  }

  detail <- detail %||% list()
  if (!is.list(detail)) invalid("detail must be a named list.")
  only_names(detail, columns, "detail")
  detail <- detail[vapply(detail, is_provided, logical(1))]
  # Held to the column's kind; a POSIXlt time becomes the POSIXct it is.
  for (name in names(detail)) {
    detail <- put(detail, name, column_value(name, detail[[name]], "detail"))
  }
  if (event_type == "analysis") {
    check_member(detail$status, c("running", "succeeded", "failed"), "detail$status")
  }
  # A JSON object column given as an empty list() is {}, never [] (which the
  # database refuses there: "must be a JSON object").
  for (name in intersect(names(detail), c("parameters", "environment", "hardware_config"))) {
    detail <- put(detail, name, empty_as_object(detail[[name]]))
  }

  edges <- list()
  for (item in as_records(inputs, "inputs")) {
    only_names(item, c("artifact_id", "role"), "inputs")
    artifact_id <- check_uuid(item$artifact_id, "inputs artifact_id")
    if (is.null(artifact_id)) invalid("inputs[[", length(edges) + 1L, "]] has no artifact_id.")
    edge <- list(artifact_id = artifact_id)
    edges[[length(edges) + 1L]] <- set_if(edge, "role", as_text(item$role, "inputs role"))
  }
  input_ids <- vapply(edges, function(e) e$artifact_id, character(1))
  if (anyDuplicated(input_ids)) invalid("inputs names an artifact more than once.")

  files <- list()
  for (item in as_records(outputs, "outputs")) {
    index <- length(files) + 1L
    only_names(item, c(OUTPUT_COLUMNS, "replaces"), "outputs")
    row <- item[vapply(item, is_provided, logical(1))]
    for (name in names(row)) row <- put(row, name, column_value(name, row[[name]], "outputs"))
    for (needed in c("storage_root_id", "relative_path", "checksum")) {
      if (!(needed %in% names(row))) invalid("outputs[[", index, "]] has no ", needed, ".")
    }
    for (key in c("artifact_id", "replaces")) {
      if (key %in% names(row)) row[[key]] <- check_uuid(row[[key]], paste("outputs", key))
    }
    check_member(row$checksum_algo, c("sha256", "md5", "blake3"), "outputs checksum_algo")
    row$storage_root_id <- as_integer(row$storage_root_id, "outputs storage_root_id")
    row$relative_path <- as_text(row$relative_path, "outputs relative_path")
    row$checksum <- as_text(row$checksum, "outputs checksum")
    if ("attributes" %in% names(row)) row <- put(row, "attributes", empty_as_object(row$attributes))
    files[[index]] <- row
  }

  record <- list(event_id = event_id, event_type = event_type,
                 occurred_at = required(as_time(occurred_at, "occurred_at"), "occurred_at"))
  record <- set_if(record, "subject_id", as_text(subject_id, "subject_id"))
  record <- set_if(record, "session_id", check_uuid(session_id, "session_id"))
  record <- set_if(record, "notes", as_text(notes, "notes"))
  if (is_provided(attributes)) record$attributes <- empty_as_object(attributes)
  record <- set_if(record, "recorded_by", private$by(recorded_by, "recorded_by"))
  record <- set_if(record, "recorded_at", as_time(recorded_at, "recorded_at"))
  record <- set_if(record, "work_key", work_key)
  # An empty list is {} here, as everywhere a jsonb object is expected.
  record$detail <- if (length(detail)) detail else json_text("{}")
  record$inputs <- edges
  record$outputs <- files
  # Bound here, so a value that cannot be written fails before any statement.
  private$columns(detail, binder())
  for (row in files) private$columns(row, binder())
  # Every number keeps its digits, a json_text() goes in as written, a time
  # carries its offset: json_encode is this package's encoder.
  text <- json_encode(record)

  bound <- binder()
  arguments <- paste0(bound$text(text, "::jsonb"), ", ", bound$text(cleaned), ", ",
                      bound$add(missing_inputs == "skip"))
  answer <- private$answer("fn_record_event", arguments, bound)
  list(event_id = answer$event_id, outcome = answer$outcome,
       output_ids = vapply(answer$outputs, function(o) o$artifact_id %||% NA_character_,
                           character(1)),
       unchanged = vapply(answer$outputs, function(o) isTRUE(o$unchanged), logical(1)),
       skipped_inputs = as.character(unlist(answer$skipped_inputs)),
       skipped_replaces = as.character(unlist(answer$skipped_replaces)))
})

# ---------------------------------------------------------------------------
# Provenance edges
# ---------------------------------------------------------------------------

# Record that an event consumed an artifact (event_input edge). An edge that
# is already recorded is an error, or with if_exists = "skip" is left as it
# is (the result is then FALSE). Edges are immutable: a skipped edge keeps
# its own role.
CarasLabDB$set("public", "add_event_input", function(event_id, artifact_id, role = NULL,
                                                     if_exists = "error") {
  if (!is.character(if_exists) || length(if_exists) != 1L ||
        !(if_exists %in% c("error", "skip"))) {
    invalid("if_exists must be one of: error, skip.")
  }
  values <- list(event_id = required(check_uuid(event_id, "event_id"), "event_id"),
                 artifact_id = required(check_uuid(artifact_id, "artifact_id"), "artifact_id"))
  values <- set_if(values, "role", as_text(role, "role"))
  if (if_exists == "error") {
    private$insert("event_input", values)
    return(TRUE)
  }
  !is.null(private$insert("event_input", values, returning = "event_id",
                          suffix = " ON CONFLICT (event_id, artifact_id) DO NOTHING"))
})

CarasLabDB$set("public", "get_event_inputs", function(event_id = NULL, artifact_id = NULL) {
  private$select_from(
    "event_input", list(event_id = check_uuid(event_id, "event_id"),
                        artifact_id = check_uuid(artifact_id, "artifact_id")),
    order_by = "event_id, artifact_id")
})

# ---------------------------------------------------------------------------
# Retrieval
# ---------------------------------------------------------------------------

# Base event rows, newest first (occurred_at DESC, event_id).
#
# By default only active rows are returned: events that have been neither
# superseded nor retracted. active_only = FALSE reads lab.event_version
# instead, i.e. every version of every event, with the columns
# superseded_by, is_retracted and is_current.
#
# tags / any_tags / not_tags are character vectors of tags ("stage:raw", a
# bare tag such as "auditory_cortex", or a wildcard "ns:*"). A row is kept
# when it currently carries every tag in tags, at least one in any_tags
# (when given) and none in not_tags; the semantics are lab.fn_tag_match's.
# A token that names a namespace or tag that does not exist raises
# CarasLabDB_tagFilterProblem instead of matching nothing.
CarasLabDB$set("public", "get_events", function(
    event_id = NULL, event_type = NULL, subject_id = NULL, session_id = NULL,
    active_only = NULL, limit = NULL, tags = NULL, any_tags = NULL, not_tags = NULL) {
  bound <- binder()
  private$select_from(
    if (private$active(active_only)) "event_active" else "event_version",
    list(event_id = check_uuid(event_id, "event_id"),
         event_type = as_text(event_type, "event_type"),
         subject_id = as_text(subject_id, "subject_id"),
         session_id = check_uuid(session_id, "session_id")),
    order_by = "occurred_at DESC, event_id", limit = limit, bound = bound,
    extra = private$tag_where("event", tags, any_tags, not_tags, bound))
})

# A base event joined to its type-specific detail table (one row). Reads
# event_active unless active_only = FALSE, so a superseded or retracted
# event is reported as not found (CarasLabDB_eventNotFound) rather than
# returned as if it were current.
CarasLabDB$set("public", "get_event_detail", function(event_id, active_only = NULL) {
  source <- private$t(if (private$active(active_only)) "event_active" else "event")
  event_id <- required(check_uuid(event_id, "event_id"), "event_id")
  found <- private$fetch(paste0("SELECT event_type FROM ", source,
                                " WHERE event_id = $1::uuid"), list(event_id))
  if (!nrow(found)) caras_stop("eventNotFound", "No event with id ", event_id, ".")
  table <- private$t(detail_table(found$event_type[1]))
  # JOIN ... USING emits event_id and event_type once, then the other
  # lab.event columns, then the other detail columns.
  private$fetch(paste0("SELECT * FROM ", source, " e JOIN ", table,
                       " d USING (event_id, event_type) WHERE event_id = $1::uuid"),
                list(event_id))
})

# The events of one type, each joined to its detail row, newest first.
#
#   runs <- db$get_events_with_detail("analysis", session_id = sid)
#   sorts <- runs[runs$pipeline_name == "kilosort4", ]
#
# One statement for all of them: get_events gives base rows only and
# get_event_detail one event. event_type is one of the nine types that have
# a detail table (CarasLabDB_unknownEventType otherwise). The rows, their
# order (occurred_at DESC, event_id), active_only (FALSE reads
# lab.event_version, with superseded_by, is_retracted and is_current), limit
# and the tag filters are get_events'; the columns are get_event_detail's
# (every lab.event column, then the detail table's other columns).
CarasLabDB$set("public", "get_events_with_detail", function(
    event_type, event_id = NULL, subject_id = NULL, session_id = NULL,
    active_only = NULL, limit = NULL, tags = NULL, any_tags = NULL, not_tags = NULL) {
  detail <- private$t(detail_table(event_type))
  source <- private$t(if (private$active(active_only)) "event_active" else "event_version")
  bound <- binder()
  extra <- private$tag_where("event", tags, any_tags, not_tags, bound)
  where <- private$where(list(event_id = check_uuid(event_id, "event_id"),
                              subject_id = as_text(subject_id, "subject_id"),
                              session_id = check_uuid(session_id, "session_id")), bound, extra)
  # JOIN ... USING emits event_id and event_type once, then the other
  # lab.event columns, then the other detail columns. No detail table has a
  # column of the event's name beside those two.
  sql <- paste0("SELECT * FROM ", source, " e JOIN ", detail,
                " d USING (event_id, event_type)", where, " ORDER BY occurred_at DESC, event_id")
  limit <- as_integer(limit, "limit", minimum = 0)
  if (!is.null(limit) && limit > 0) sql <- paste0(sql, " LIMIT ", number_text(limit))
  private$fetch(sql, bound$values())
})

# ---------------------------------------------------------------------------
# Retraction and the integrity report
# ---------------------------------------------------------------------------

# Withdraw an event that should never have been recorded; returns the
# retraction_id. A correction (supersede_event) replaces a statement of fact
# with a better one; a retraction withdraws a row that should not exist at
# all. The event stays in the database, but event_active -- and so the
# readers by default -- stop returning it. Only the current version of an
# event can be retracted, and only once. The files the event produced are
# not retracted with it: check_integrity reports them as
# artifact_producer_retracted until each is retracted or re-pointed.
CarasLabDB$set("public", "retract_event", function(event_id, reason, retracted_by = NULL) {
  private$retract("event", event_id, reason, retracted_by)
})

# Withdraw an artifact (file registration) made by mistake; returns the
# retraction_id. The row stays, and artifact_active -- so get_artifacts by
# default -- stops returning it. Nothing on disk is touched.
CarasLabDB$set("public", "retract_artifact", function(artifact_id, reason,
                                                      retracted_by = NULL) {
  private$retract("artifact", artifact_id, reason, retracted_by)
})

CarasLabDB$set("private", "retract", function(kind, entity_id, reason, by) {
  if (!is.character(reason) || length(reason) != 1L || is.na(reason) ||
        !nzchar(trimws(reason))) {
    caras_stop("reasonRequired", "A reason is required to retract an ", kind,
               ": say why the row is withdrawn.")
  }
  entity_id <- required(check_uuid(entity_id, paste0(kind, "_id")), paste0(kind, "_id"))
  bound <- binder()
  sql <- paste0("SELECT ", private$t("fn_retract"), "(", bound$text(kind), ", ",
                bound$text(entity_id, "::uuid"), ", ", bound$text(reason), ", ",
                bound$text(private$by(by, "retracted_by"), "::uuid"), ") AS retraction_id")
  as.numeric(private$fetch(sql, bound$values())$retraction_id[1])
})

# The retraction log, oldest first: which events and artifacts were
# withdrawn, and why.
CarasLabDB$set("public", "get_retractions", function(kind = NULL, event_id = NULL,
                                                     artifact_id = NULL) {
  check_member(kind, c("event", "artifact"), "kind")
  private$select_from(
    "retraction", list(entity_kind = as_text(kind, "kind"),
                       event_id = check_uuid(event_id, "event_id"),
                       artifact_id = check_uuid(artifact_id, "artifact_id")),
    order_by = "retraction_id")
})

# The database's integrity report (lab.fn_check_integrity()). One row per
# finding, errors first: severity ('error' or 'warning'), check_name, subject
# (the id of the row concerned) and detail. No rows means nothing needs
# attention.
CarasLabDB$set("public", "check_integrity", function() {
  private$fetch(paste0(
    "SELECT severity, check_name, subject, detail FROM ", private$t("fn_check_integrity"),
    "() ORDER BY (severity = 'error') DESC, severity, check_name, subject"))
})
