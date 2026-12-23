function updateSubject(obj, subjectId, opts)
%UPDATESUBJECT In-place update of a subject dimension row.
%
%   updateSubject(db, subjectId, Name=Value) updates the mutable descriptive
%   columns of lab.subject for the given natural-key SubjectId. Unlike events
%   and artifacts, the subject dimension is NOT append-only (no immutability
%   trigger), so corrections are ordinary UPDATEs. The database records the
%   previous row, the new row and the login that changed it in
%   lab.row_history.
%
%   Only the arguments you supply are changed; omitted ones are left untouched
%   (they are not set to NULL -- use Clear= for that). The natural key
%   subject_id is never changed here: renaming an animal is identity
%   maintenance, done by an administrator with lab.fn_rename_subject.
%
%   Name=Value:
%       ProjectId    - project the subject belongs to (uuid)
%       SpeciesCode  - species lookup code
%       Sex          - "M" | "F" | "U"
%       Strain, Genotype, Source, Notes - free text
%       DateOfBirth  - datetime (date part is stored)
%       Clear        - database column names to set to NULL, any of
%                      "species_code", "strain", "genotype", "source",
%                      "date_of_birth", "notes". (project_id and sex cannot
%                      be NULL.) A column cannot be both cleared and set:
%                      that raises CarasLabDB:clearAndSet.
%       Expect       - a struct, column of lab.subject = the value you loaded
%                      for it. The row is written only if each column named
%                      still holds that value: the comparison is the
%                      database's, in the UPDATE itself, so nobody's change
%                      between your read and your write is overwritten.
%                      Otherwise CarasLabDB:rowChanged, naming what each
%                      differing column holds now, and nothing is written.
%                      Name only the columns to compare; one may or may not be
%                      written too. missing, NaN, NaT or [] expects NULL (no
%                      value). A date is a datetime or "yyyy-MM-dd"; a time
%                      needs its zone (CarasLabDB:unzonedTime): one read back
%                      from the database is this computer's local time, so set
%                      its TimeZone to "local" first.
%
%   Example:
%       db.updateSubject("SUBJ-ID-0421", Strain="wild-type", Notes="re-typed");
%       db.updateSubject("SUBJ-ID-0421", Clear=["genotype", "notes"]);
%       db.updateSubject("SUBJ-ID-0421", ProjectId=newProjectId);
%       T = db.getSubjects(SubjectId="SUBJ-ID-0421");
%       db.updateSubject("SUBJ-ID-0421", Sex="M", Expect=struct("sex", T.sex(1)));
%
%   See also CARASLABDB, ADDSUBJECT, UPDATESESSION.

    arguments
        obj (1,1) CarasLabDB
        subjectId (1,1) string
        opts.ProjectId (1,1) string = string(missing)
        opts.SpeciesCode (1,1) string = string(missing)
        opts.Sex (1,1) string = string(missing)
        opts.Strain (1,1) string = string(missing)
        opts.Genotype (1,1) string = string(missing)
        opts.Source (1,1) string = string(missing)
        opts.DateOfBirth (1,1) datetime = NaT
        opts.Notes (1,1) string = string(missing)
        opts.Clear (1,:) string = strings(1, 0)
        opts.Expect (1,1) struct = struct()
    end

    obj.pCheckMember(opts.Sex, ["M", "F", "U"], "Sex");

    s = struct();
    s = obj.pSet(s, "project_id", opts.ProjectId);
    s = obj.pSet(s, "species_code", opts.SpeciesCode);
    s = obj.pSet(s, "sex", opts.Sex);
    s = obj.pSet(s, "strain", opts.Strain);
    s = obj.pSet(s, "genotype", opts.Genotype);
    s = obj.pSet(s, "source", opts.Source);
    if obj.pIsProvided(opts.DateOfBirth)
        s.date_of_birth = string(opts.DateOfBirth, "yyyy-MM-dd");
    end
    s = obj.pSet(s, "notes", opts.Notes);
    % Clear= names columns; pApplyClear admits only this fixed list of the
    % nullable ones, so the names never reach the SQL as caller text.
    s = obj.pApplyClear(s, opts.Clear, ...
        ["species_code", "strain", "genotype", "source", "date_of_birth", "notes"]);

    expected = obj.pExpect(opts.Expect, struct( ...
        "subject_id", "text", "project_id", "uuid", "species_code", "text", "sex", "text", ...
        "strain", "text", "genotype", "text", "source", "text", "date_of_birth", "date", ...
        "notes", "text", "created_at", "time", "created_by", "uuid", "created_login", "text"));

    % subject_id is a hand-typed natural key, so a typo here would otherwise
    % update zero rows and report success; RETURNING reports the row count.
    n = obj.pUpdate(obj.pT("subject"), s, "subject_id = " + obj.sqlLiteral(subjectId), "subject_id", ...
        expected);
    if n == 0
        error("CarasLabDB:subjectNotFound", "No subject with id %s.", subjectId);
    end
end
