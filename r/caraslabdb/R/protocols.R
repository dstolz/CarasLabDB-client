# The breeding colony and the IACUC protocols: breeder pairs, litters,
# protocols and the protocol log. Methods of CarasLabDB; see client.R.

# attributes = of an assignment: NULL, a named list, or json_text() (sent as
# written).
protocol_attributes <- function(x) {
  if (!is_provided(x)) return(NULL)
  if (inherits(x, "caraslabdb_json")) return(x)
  if (is.list(x) && (!length(x) || !is.null(names(x)))) return(x)
  invalid("attributes must be a named list or json_text() (a JSON object), not ",
          class(x)[1], ".")
}

# The breeder pairs (lab.breeder_pair), ordered by pair_code. subject_id
# keeps the pairs whose dam or sire that subject is. A filter left out
# (NULL) is not applied.
CarasLabDB$set("public", "get_breeder_pairs", function(pair_code = NULL, subject_id = NULL) {
  bound <- binder()
  extra <- character()
  subject_id <- as_text(subject_id, "subject_id")
  if (!is.null(subject_id)) {
    extra <- paste0("(dam_subject_id = ", bound$text(subject_id), " OR sire_subject_id = ",
                    bound$text(subject_id), ")")
  }
  private$select_from("breeder_pair", list(pair_code = as_text(pair_code, "pair_code")),
                      order_by = "pair_code", bound = bound, extra = extra)
})

# The litters (lab.litter), ordered by pair_code, litter_number, litter_id.
# n_pups is the count the breeding record gives, which can be fewer than the
# animals filed under the litter; scheduled_wean_on is the date the record
# plans, not a wean that happened.
CarasLabDB$set("public", "get_litters", function(litter_id = NULL, pair_code = NULL) {
  private$select_from("litter", list(litter_id = as_text(litter_id, "litter_id"),
                                     pair_code = as_text(pair_code, "pair_code")),
                      order_by = "pair_code, litter_number, litter_id")
})

# The IACUC protocols (lab.protocol), ordered by code. Each row has
# is_expired as well, the database's answer at its now()
# (lab.fn_protocol_expired: in force through expires_on, by the calendar
# date in America/New_York; NA when expires_on is not recorded). The
# approved numbers per species are in get_protocol_usage.
CarasLabDB$set("public", "get_protocols", function(code = NULL) {
  bound <- binder()
  where <- private$where(list(code = as_text(code, "code")), bound)
  sql <- paste0("SELECT p.*, ", private$t("fn_protocol_expired"),
                "(p.expires_on) AS is_expired FROM ", private$t("protocol"), " p", where,
                " ORDER BY p.code")
  private$fetch(sql, bound$values())
})

# Insert a breeder pair (lab.breeder_pair); returns its pair_code. The dam
# and sire are subjects that exist; either may be left out (not recorded).
# arrived_on and retired_on are dates (a Date, or text written YYYY-MM-DD); a
# retired pair has retired_on. A pair is changed with update_breeder_pair;
# every change is in lab.row_history.
CarasLabDB$set("public", "add_breeder_pair", function(pair_code, dam_subject_id = NULL,
                                                      sire_subject_id = NULL, arrived_on = NULL,
                                                      retired_on = NULL, notes = NULL,
                                                      created_by = NULL) {
  values <- list(pair_code = required(as_text(pair_code, "pair_code"), "pair_code"))
  values <- set_if(values, "dam_subject_id", as_text(dam_subject_id, "dam_subject_id"))
  values <- set_if(values, "sire_subject_id", as_text(sire_subject_id, "sire_subject_id"))
  values <- set_if(values, "arrived_on", as_date(arrived_on, "arrived_on"))
  values <- set_if(values, "retired_on", as_date(retired_on, "retired_on"))
  values <- set_if(values, "notes", as_text(notes, "notes"))
  values <- set_if(values, "created_by", private$by(created_by, "created_by"))
  private$insert_returning("breeder_pair", values, "pair_code")
})

# In-place update of a breeder pair (lab.row_history records the change).
# Only the arguments supplied are changed. clear = names columns to set to
# NULL, any of dam_subject_id, sire_subject_id, arrived_on, retired_on,
# notes. The pair_code and who created the pair are never changed.
# CarasLabDB_breederPairNotFound when the code matches no pair.
CarasLabDB$set("public", "update_breeder_pair", function(
    pair_code, dam_subject_id = NULL, sire_subject_id = NULL, arrived_on = NULL,
    retired_on = NULL, notes = NULL, clear = NULL) {
  values <- list()
  values <- set_if(values, "dam_subject_id", as_text(dam_subject_id, "dam_subject_id"))
  values <- set_if(values, "sire_subject_id", as_text(sire_subject_id, "sire_subject_id"))
  values <- set_if(values, "arrived_on", as_date(arrived_on, "arrived_on"))
  values <- set_if(values, "retired_on", as_date(retired_on, "retired_on"))
  values <- set_if(values, "notes", as_text(notes, "notes"))
  values <- apply_clear(values, clear, c("dam_subject_id", "sire_subject_id", "arrived_on",
                                         "retired_on", "notes"))
  changed <- private$update("breeder_pair", values, "pair_code",
                            required(as_text(pair_code, "pair_code"), "pair_code"))
  if (identical(as.integer(changed), 0L)) {
    caras_stop("breederPairNotFound", "No breeder pair with code ", pair_code, ".")
  }
  invisible(NULL)
})

# Insert a litter (lab.litter); returns its litter_id. n_pups is the count
# the breeding record gives, kept as the record has it; scheduled_wean_on is
# the date the record plans for weaning, not a wean that happened.
# claimed_by is a person_id; litter_number the pair's 1st, 2nd, ... litter.
# A litter is changed with update_litter.
CarasLabDB$set("public", "add_litter", function(litter_id, pair_code = NULL, litter_number = NULL,
                                                born_on = NULL, n_pups = NULL,
                                                scheduled_wean_on = NULL, claimed_by = NULL,
                                                notes = NULL, created_by = NULL) {
  values <- list(litter_id = required(as_text(litter_id, "litter_id"), "litter_id"))
  values <- set_if(values, "pair_code", as_text(pair_code, "pair_code"))
  values <- set_if(values, "litter_number", as_integer(litter_number, "litter_number", 1))
  values <- set_if(values, "born_on", as_date(born_on, "born_on"))
  values <- set_if(values, "n_pups", as_integer(n_pups, "n_pups", 0))
  values <- set_if(values, "scheduled_wean_on", as_date(scheduled_wean_on, "scheduled_wean_on"))
  values <- set_if(values, "claimed_by", check_uuid(claimed_by, "claimed_by"))
  values <- set_if(values, "notes", as_text(notes, "notes"))
  values <- set_if(values, "created_by", private$by(created_by, "created_by"))
  private$insert_returning("litter", values, "litter_id")
})

# In-place update of a litter (lab.row_history records the change). Only the
# arguments supplied are changed. clear = names columns to set to NULL, any
# of pair_code, litter_number, born_on, n_pups, scheduled_wean_on,
# claimed_by, notes. The litter_id and who created the litter are never
# changed. CarasLabDB_litterNotFound when the id matches no litter.
CarasLabDB$set("public", "update_litter", function(
    litter_id, pair_code = NULL, litter_number = NULL, born_on = NULL, n_pups = NULL,
    scheduled_wean_on = NULL, claimed_by = NULL, notes = NULL, clear = NULL) {
  values <- list()
  values <- set_if(values, "pair_code", as_text(pair_code, "pair_code"))
  values <- set_if(values, "litter_number", as_integer(litter_number, "litter_number", 1))
  values <- set_if(values, "born_on", as_date(born_on, "born_on"))
  values <- set_if(values, "n_pups", as_integer(n_pups, "n_pups", 0))
  values <- set_if(values, "scheduled_wean_on", as_date(scheduled_wean_on, "scheduled_wean_on"))
  values <- set_if(values, "claimed_by", check_uuid(claimed_by, "claimed_by"))
  values <- set_if(values, "notes", as_text(notes, "notes"))
  values <- apply_clear(values, clear, c("pair_code", "litter_number", "born_on", "n_pups",
                                         "scheduled_wean_on", "claimed_by", "notes"))
  changed <- private$update("litter", values, "litter_id",
                            required(as_text(litter_id, "litter_id"), "litter_id"))
  if (identical(as.integer(changed), 0L)) {
    caras_stop("litterNotFound", "No litter with id ", litter_id, ".")
  }
  invisible(NULL)
})

# Insert an IACUC protocol (lab.protocol); returns its code. expires_on is
# the last day of the approval: the protocol is in force through it
# (lab.fn_protocol_expired). The approved number of animals per species is
# set_protocol_species_limit. A protocol is changed with update_protocol.
CarasLabDB$set("public", "add_protocol", function(code, title = NULL, description = NULL,
                                                  approved_on = NULL, expires_on = NULL,
                                                  created_by = NULL) {
  values <- list(code = required(as_text(code, "code"), "code"))
  values <- set_if(values, "title", as_text(title, "title"))
  values <- set_if(values, "description", as_text(description, "description"))
  values <- set_if(values, "approved_on", as_date(approved_on, "approved_on"))
  values <- set_if(values, "expires_on", as_date(expires_on, "expires_on"))
  values <- set_if(values, "created_by", private$by(created_by, "created_by"))
  private$insert_returning("protocol", values, "code")
})

# In-place update of a protocol (lab.row_history records the change). Only
# the arguments supplied are changed. clear = names columns to set to NULL,
# any of title, description, approved_on, expires_on. The code and who
# created the protocol are never changed. CarasLabDB_protocolNotFound when the
# code matches no protocol.
CarasLabDB$set("public", "update_protocol", function(code, title = NULL, description = NULL,
                                                     approved_on = NULL, expires_on = NULL,
                                                     clear = NULL) {
  values <- list()
  values <- set_if(values, "title", as_text(title, "title"))
  values <- set_if(values, "description", as_text(description, "description"))
  values <- set_if(values, "approved_on", as_date(approved_on, "approved_on"))
  values <- set_if(values, "expires_on", as_date(expires_on, "expires_on"))
  values <- apply_clear(values, clear, c("title", "description", "approved_on", "expires_on"))
  changed <- private$update("protocol", values, "code", required(as_text(code, "code"), "code"))
  if (identical(as.integer(changed), 0L)) {
    caras_stop("protocolNotFound", "No protocol with code ", code, ".")
  }
  invisible(NULL)
})

# Set how many animals of a species a protocol is approved for, as the
# approval letter states it (lab.protocol_species_limit). A species the
# protocol has no number for yet gets one; one it has is changed (the
# previous row is kept in lab.row_history). note replaces the note when given
# and is left as it is when not; clear = "note" removes it. created_by names
# who entered a new row (default: the current person) and is never changed on
# an existing one. A number is not removed: set it to 0.
CarasLabDB$set("public", "set_protocol_species_limit", function(protocol_code, species_code,
                                                                approved_n, note = NULL,
                                                                clear = NULL, created_by = NULL) {
  values <- list(
    protocol_code = required(as_text(protocol_code, "protocol_code"), "protocol_code"),
    species_code = required(as_text(species_code, "species_code"), "species_code"),
    approved_n = required(as_integer(approved_n, "approved_n", 0), "approved_n"))
  values <- set_if(values, "note", as_text(note, "note"))
  values <- apply_clear(values, clear, "note")
  values <- set_if(values, "created_by", private$by(created_by, "created_by"))
  update <- "approved_n = EXCLUDED.approved_n"
  if ("note" %in% names(values)) update <- paste0(update, ", note = EXCLUDED.note")
  private$insert("protocol_species_limit", values,
                 suffix = paste0(" ON CONFLICT (protocol_code, species_code) DO UPDATE SET ",
                                 update))
  invisible(NULL)
})

# Put a subject on an IACUC protocol; returns the assignment_id. Appends a
# row to the protocol log through lab.fn_assign_protocol. The subject's
# protocol now is its latest assignment that has not been withdrawn; the
# earlier ones stay as its history.
#
# assigned_on is the date the animal went onto the protocol, as the record
# says (a Date, or text written YYYY-MM-DD); leave it out when the record
# gives none, and it is stored as not recorded (NULL), never as a date made
# up. attributes (a named list or json_text()) says where the row came from.
# assigned_by defaults to the current person.
#
# The database refuses an unknown subject or protocol, the protocol the
# subject is on now (to correct that assignment, withdraw it and assign
# again), and a date earlier than the current assignment's. It does not
# refuse a protocol that has expired or that would go over its approved
# number: check_integrity reports those.
CarasLabDB$set("public", "assign_protocol", function(subject_id, protocol_code,
                                                     assigned_on = NULL, note = NULL,
                                                     attributes = NULL, assigned_by = NULL) {
  subject_id <- required(as_text(subject_id, "subject_id"), "subject_id")
  protocol_code <- required(as_text(protocol_code, "protocol_code"), "protocol_code")
  bound <- binder()
  sql <- paste0(
    "SELECT ", private$t("fn_assign_protocol"), "(", bound$text(subject_id), ", ",
    bound$text(protocol_code), ", ", bound$text(as_date(assigned_on, "assigned_on"), "::date"),
    ", ", bound$text(as_text(note, "note")), ", ",
    bound$add(protocol_attributes(attributes), "attributes"), ", ",
    bound$text(private$by(assigned_by, "assigned_by"), "::uuid"), ") AS assignment_id")
  as.numeric(private$fetch(sql, bound$values())$assignment_id[1])
})

# Withdraw a protocol assignment entered in error; returns the
# withdrawal_id. Writes a lab.protocol_assignment_withdrawal row through
# lab.fn_withdraw_protocol_assignment. The assignment stays in the log
# (get_protocol_assignments(current_only = FALSE) shows it with
# is_withdrawn), but it is no longer the subject's protocol now and no
# longer counted against the protocol's approved number; withdrawing a
# subject's latest assignment makes the one before it current again. reason
# is required. An assignment is withdrawn once, for good: to put the subject
# back on the protocol, assign it again. withdrawn_by defaults to the
# current person.
CarasLabDB$set("public", "withdraw_protocol_assignment", function(assignment_id, reason,
                                                                  withdrawn_by = NULL) {
  if (!is.character(reason) || length(reason) != 1L || is.na(reason) ||
        !nzchar(trimws(reason))) {
    caras_stop("reasonRequired", "A reason is required to withdraw a protocol assignment: ",
               "say why it was entered in error.")
  }
  assignment_id <- required(as_integer(assignment_id, "assignment_id"), "assignment_id")
  bound <- binder()
  sql <- paste0("SELECT ", private$t("fn_withdraw_protocol_assignment"), "(",
                bound$text(number_text(assignment_id), "::bigint"), ", ", bound$text(reason),
                ", ", bound$text(private$by(withdrawn_by, "withdrawn_by"), "::uuid"),
                ") AS withdrawal_id")
  as.numeric(private$fetch(sql, bound$values())$withdrawal_id[1])
})

# Which protocol each subject is on, or the whole protocol log. With
# current_only = TRUE (the default) reads lab.protocol_assignment_current:
# one row per subject, its protocol now (its latest assignment, in the order
# the database took them, that has not been withdrawn); protocol_code then
# gives the subjects on that protocol now. With current_only = FALSE reads
# lab.protocol_assignment_history: every assignment, withdrawn ones
# included, with is_withdrawn, is_current and the withdrawal (reason, who,
# when). assigned_on is NA where the record gives no date; attributes is
# JSON text. Ordered by subject_id, assignment_id.
CarasLabDB$set("public", "get_protocol_assignments", function(subject_id = NULL,
                                                              protocol_code = NULL,
                                                              current_only = TRUE) {
  current <- flag_or(current_only, "current_only", TRUE)
  table <- if (current) "protocol_assignment_current" else "protocol_assignment_history"
  private$select_from(table, list(subject_id = as_text(subject_id, "subject_id"),
                                  protocol_code = as_text(protocol_code, "protocol_code")),
                      order_by = "subject_id, assignment_id")
})

# How each protocol is used, per species (lab.protocol_usage). One row per
# (protocol, species) with an approved number or an animal assigned:
# approved_n (NA when none is recorded for the species), n_ever_assigned
# (distinct subjects ever assigned and not withdrawn: what the approved number
# counts), n_current_alive (on it now and not endpointed), n_remaining
# (approved_n - n_ever_assigned, below 0 when over) and limit_note. Subjects
# with no species recorded are a row with species_code NA, which a
# species_code filter does not match. Ordered by protocol_code, species_code
# (NA last).
CarasLabDB$set("public", "get_protocol_usage", function(protocol_code = NULL,
                                                        species_code = NULL) {
  private$select_from("protocol_usage",
                      list(protocol_code = as_text(protocol_code, "protocol_code"),
                           species_code = as_text(species_code, "species_code")),
                      order_by = "protocol_code, species_code")
})
