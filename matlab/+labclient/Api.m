classdef Api
    % labclient.Api  The version of this package's interface, for the programs that record through it.
    %   Each program pins its own copy of this client (the git submodule
    %   external/CarasLabDB-client), so a MATLAB can hold a copy older than
    %   the program that runs in it needs. A program asks once, through
    %   useLabClient, where it decides whether the lab database can be used:
    %
    %     [ok, why] = useLabClient(10)
    %
    %   or, when the package is on the path already:
    %
    %     [ok, why] = labclient.Api.atLeast(10)   % WHY says what to do when it is older
    %     v = labclient.Api.Version               % a whole number
    %
    %   Version goes up by one in every pull request that changes something a
    %   program can call, or the meaning of something it calls. It does not
    %   go up for a change no program can see. What each version added:
    %
    %     1-9  The package before the lab database client got a repository of
    %          its own (CarasLabDB-client), kept inside the server's
    %          repository. Copies of 9 or less are refused by useLabClient(10).
    %     10   The client repository: this package under matlab/ of
    %          CarasLabDB-client, put on the path by useLabClient only.
    %          A record has a tool: Bundles.event / edges / files take Tool=
    %          (required, ^[a-z][a-z0-9_]*$), a bundle has a top-level member
    %          tool and format caraslabdb-bundle/2 (dataset.tool and
    %          Bundles.Untagged are gone); each tool has an outbox and hash
    %          folder of its own (tools/<tool>/outbox, tools/<tool>/hashing in
    %          DB.folder()), and a MATLAB looks at, counts and sends only the
    %          tools registered in it (Sync.registerTool(name, hooks), hooks
    %          optional; TakesUntagged is gone). Outbox.list has a tool
    %          column; Outbox methods that take an id find it among the
    %          registered tools, with Tool= to name one. CarasLabDB.recordEvent
    %          writes through the server function lab.fn_record_event.
    %     11   Copies (the server's lab.artifact_copy): CarasLabDB
    %          recordArtifactCopy (the copy's row, its check and the copy
    %          record in one transaction), markArtifactCopy (two registered
    %          files are a copy and its source) and getArtifactCopies.
    %     12   recordArtifactMove and recordArtifactCopy carry the file's
    %          current tags and variables onto its row at the new place, in
    %          their transaction, overwriting nothing there; their result
    %          has TagsCarried, VariablesCarried and NotCarried, and what is
    %          left out is a CarasLabDB:notCarried warning.
    %     13   The local file cache: labclient.FileCache (pathOf, fetch, folder,
    %          prefetch, entryAt, load, bytes, pin, unpin, remove, removeAll,
    %          tidy, verify, list, status, refresh), labclient.MemoryCache, the
    %          Cache settings (labclient.Settings) and the Local cache window
    %          (labclient.CachePanel, opened from the Database window).
    %     14   macOS and Linux: DB.folder() is ~/Library/Application
    %          Support/caraslabdb/client on macOS and
    %          $XDG_DATA_HOME/caraslabdb/client (else
    %          ~/.local/share/caraslabdb/client) on Linux (DB.folderFor gives
    %          each platform's rule); paths on macOS are taken as ignoring
    %          letter case, as on Windows (labclient.caseBlind, used by
    %          pathKey, Roots, FileCache and CarasLabDB.addArtifactFromFile).
    %     15   The breeding colony and IACUC protocols are written through
    %          CarasLabDB too: addBreederPair / updateBreederPair, addLitter /
    %          updateLitter, addProtocol / updateProtocol and
    %          setProtocolSpeciesLimit (the approved number of a species).
    %     16   CarasLabDB.addArtifactVerification records through
    %          lab.fn_record_verification: a check that finds the file's
    %          latest result again is counted as a repeat of that result's
    %          row, whose id it returns, not a new row; recordArtifactMove /
    %          recordArtifactCopy record their check the same way, and
    %          getArtifactVerifications gives each row n_checks and
    %          last_verified_at / last_verified_by / last_verified_login.
    %     17   CarasLabDB.ClientVersion: the code version of this client,
    %          two digits of the year and a capital letter ("27A", then
    %          "27B", ...; text, so one is later than another by its text).
    %     18   What a record may say, and what a send does with it:
    %          - a file or folder name that ends in a period or a space is
    %            not taken (Roots.pathProblem, as the database's path
    %            CHECKs: Windows drops both); a record naming one is held;
    %          - a tag folds only the letters A-Z, and one with a character
    %            outside ASCII is refused, never rewritten (labclient.Tags,
    %            CarasLabDB.normalizeTag / parseTag: lab.fn_canonical_tag);
    %          - an item made without ArtifactId= can be sent in a files
    %            record and in a record that is a copy: its file gets the
    %            database's id, and sent again it is found by its place and
    %            bytes (FakeBackend, as the database, refuses "" for an id);
    %          - a statement the database refused fails with its reason,
    %            whatever word of an outage its message echoes from a value;
    %            only a failure that is not such a refusal is judged by its
    %            words (Sync.kindOf);
    %          - a dataset folder whose recording is byte for byte another
    %            subject's is held, and does not take that session;
    %          - a number in a record keeps every digit (2/3 is written
    %            0.6666666666666666, not jsonencode's 0.666666666666667);
    %            a record without such a number is written as before, with
    %            the digest it had;
    %          - CarasLabDB.sqlLiteral writes a single as the shortest
    %            decimal that reads back as that single (71.9, not
    %            71.9000015258789).
    %     19   CarasLabDB.addLitterPups registers the pups of a litter (a
    %          subject and a birth event each, all or none, with the litter's
    %          date and the pair's dam and sire), and addLitter takes them
    %          with Pups=, ProjectId= and SpeciesCode= in the same step.
    %     20   What is written, and what a send does with a record:
    %          - CarasLabDB.addHusbandryBatch takes EventIds=, one uuid per
    %            row: the same sheet sent again is stored once, another
    %            sheet under those ids is CarasLabDB:idConflict;
    %          - a single given to setVariable, addHusbandryBatch or an
    %            add*Event argument is stored as the number given (71.9, not
    %            71.9000015258789);
    %          - a struct sent to a jsonb column keeps every digit of its
    %            numbers (2/3 is 0.6666666666666666), and a datetime in it
    %            must carry its time zone (CarasLabDB:unzonedTime);
    %          - the timer opens no window: a record that needs a subject
    %            shows on the lamp and is assigned from the Database window
    %            (Sync.start(Parent=) is accepted and shows nothing over
    %            it);
    %          - a behavior record whose file is also a recording's is an
    %            event of its own: only an event of the same type makes a
    %            record a copy, and an empty file never does;
    %          - records not tried yet are sent before those that wait; an
    %            edges record that waited 14 days is held; its edges go to
    %            the event's version in force, and an input is also found
    %            by its place and sha256;
    %          - Outbox.put raises labclient:writeJsonFile:CannotWrite, with
    %            nothing changed, when a record cannot be written whole
    %            (a full disk); Outbox.unreadable, counts().unreadable and
    %            flush().unreadable give damaged files, and Outbox.list
    %            (State=) takes several states.
    %          - a correction (supersedeEvent, Supersedes= on an add*Event)
    %            also takes over an input edge or a file that another
    %            computer added to the old event while it began.
    %     21   A correction, a move and a copy are written by the server's
    %          functions (lab.fn_supersede_event, fn_supersede_artifact,
    %          fn_record_artifact_move, fn_record_artifact_copy), in all
    %          three clients:
    %          - a wrong override name is CarasLabDB:invalidValue, with
    %            every one named, and an override of a column the database
    %            stamps is refused (it was ignored);
    %          - Supersedes= of an id that is not there is
    %            CarasLabDB:eventNotFound / artifactNotFound;
    %          - recordArtifactMove / recordArtifactCopy refuse a time
    %            without its zone (CarasLabDB:unzonedTime);
    %          - a new file of an event that was corrected is refused by
    %            the database, and a files record that meets this is sent
    %            to the version in force; FakeBackend refuses the same and
    %            has Meanwhile, for a test of such a race.
    %     22   The transition from the lab's master log, times, and copies:
    %          - until cut-over (CarasLabDB.getColonyEntry is "master_log")
    %            every write of a colony record, a new subject among them,
    %            is CarasLabDB:colonyInMasterLog whichever method sends it;
    %            the subject window says where new animals are entered and
    %            does not offer to create one, and Backend.colonyEntry reads
    %            the switch (FakeBackend.ColonyEntry sets it for a test);
    %          - CarasLabDB.nextPupIds(n): the subject ids the next pups get;
    %          - the correction of a form entry that was withdrawn is
    %            CarasLabDB:entryWithdrawn;
    %          - every datetime given to CarasLabDB for a moment must carry
    %            its time zone (CarasLabDB:unzonedTime): OccurredAt and
    %            RecordedAt of an add*Event, supersedeEvent, addSession,
    %            updateSession, addHusbandryBatch, addArtifactVerification,
    %            addArtifactDisposition (it was read as local time);
    %          - a recording or behavior record whose raw files are an
    %            event's already is filed as a copy only when its time, and
    %            each Detail column both give, are that event's; otherwise it
    %            is held (Sync.CopyDiffers) with both values, for a person,
    %            who may choose "File as copy" in the Database window.
    %     23   Help: labclient.Help (url, open, settings), the pages of the
    %          client's wiki by the topics of wiki/help-topics.json; every
    %          window of the package has a Help button and F1.
    %     24   CarasLabDB's in-place updates take Expect= (a struct, column =
    %          the value loaded): updateSubject, updateSession, updateProject,
    %          updateProjectMember, updateProjectArtifact, updateBreederPair,
    %          updateLitter, updateProtocol, setProtocolSpeciesLimit,
    %          updateScanDirectory, updateTagNamespace and
    %          updateVariableDefinition write only if the row still holds it,
    %          decided in the statement that writes, else
    %          CarasLabDB:rowChanged with nothing written.
    %     25   Work that two programs record is one event: Bundles.event
    %          takes WorkKey= (the name of the work itself, the same from
    %          every program; Bundles.isWorkKey; a record without one is
    %          byte for byte what it was), as do CarasLabDB.recordEvent and
    %          a backend's recordEvent (req.WorkKey). The record that
    %          arrives second is answered "same_work" with the event that
    %          records the work (out.EventId), nothing written; the sender
    %          then adds to that event the inputs and files it lacks. A
    %          work whose event was retracted, or that is of another
    %          session or subject, is CarasLabDB:workConflict.
    %     26   CarasLabDB.getEventsWithDetail(eventType, ...): the events of
    %          one type, each joined to its detail row, in one read (the
    %          rows, order, Limit= and tag filters of getEvents; the columns
    %          of getEventDetail).
    %
    %   The version is about what programs call. The format of a record
    %   (labclient.Bundles.Format) and the schema of the database
    %   (CarasLabDB.SchemaVersionExpected) have their own, and so has the
    %   code of this repository (CarasLabDB.ClientVersion, the file VERSION),
    %   which the lab advances and no program asks for.
    %
    %   See also labclient.Bundles, labclient.Sync, labclient.CarasBackend.

    properties (Constant)
        Version = 26   % see the list above when this changes, and add to it
    end

    methods (Static)
        function [ok, why] = atLeast(needed)
            %atLeast  Whether this package's interface is version NEEDED or later; WHY is "" or what to do.
            arguments
                needed (1,1) double {mustBeInteger, mustBePositive}
            end
            ok = labclient.Api.Version >= needed;
            why = "";
            if ~ok
                why = sprintf("The labclient package on the MATLAB path is version %d of its interface; " + ...
                    "version %d or later is needed. Update the submodule external/CarasLabDB-client of this program.", ...
                    labclient.Api.Version, needed);
            end
        end
    end
end
