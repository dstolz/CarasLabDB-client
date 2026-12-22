function sql = pLitterPupsCall(obj, litterSql, pups, opts)
%PLITTERPUPSCALL The call of lab.fn_add_litter_pups for PUPS, as SQL text.
%   LITTERSQL is the litter's id as SQL: a literal (ADDLITTERPUPS) or the
%   class's own column reference (ADDLITTER), never text from a caller. OPTS
%   has ProjectId, SpeciesCode and CreatedBy. PUPS is checked here, before
%   anything is sent: subject ids, or a table with subject_id, sex and
%   birth_weight_g.

    arguments
        obj (1,1) CarasLabDB
        litterSql (1,1) string
        pups
        opts (1,1) struct
    end

    if ~obj.pIsProvided(opts.ProjectId)
        error("CarasLabDB:invalidValue", "ProjectId is required: every subject belongs to a project.");
    end
    list = local_pupsJson(pups);
    sql = obj.pT("fn_add_litter_pups") + "(" + litterSql + ", " + ...
        obj.sqlLiteral(CarasLabDB.jsonText(list)) + ", " + ...
        obj.sqlLiteral(opts.ProjectId) + "::uuid, " + obj.sqlLiteral(opts.SpeciesCode) + ", " + ...
        obj.sqlLiteral(obj.pCreatedBy(opts.CreatedBy)) + "::uuid)";
end

% -------------------------------------------------------------------------
function list = local_pupsJson(pups)
%LOCAL_PUPSJSON The JSON list lab.fn_add_litter_pups takes, from ids or a table.
    if istable(pups)
        names = string(pups.Properties.VariableNames);
        other = setdiff(names, ["subject_id", "sex", "birth_weight_g"]);
        if ~isempty(other)
            error("CarasLabDB:invalidValue", ...
                "A pup has a subject_id, a sex and a birth_weight_g, not %s.", strjoin(other, ", "));
        end
        if ~ismember("subject_id", names)
            error("CarasLabDB:invalidValue", "The table of pups needs a subject_id variable.");
        end
        n = height(pups);
        ids = local_text(pups.subject_id, n, "subject_id");
        sex = repmat(string(missing), n, 1);
        if ismember("sex", names)
            sex = local_text(pups.sex, n, "sex");
        end
        weight = NaN(n, 1);
        if ismember("birth_weight_g", names)
            weight = pups.birth_weight_g;
            if ~(isnumeric(weight) && isreal(weight) && isequal(size(weight), [n 1]))
                error("CarasLabDB:invalidValue", ...
                    "birth_weight_g must be a single numeric column (NaN where it was not measured).");
            end
        end
    elseif isstring(pups) || ischar(pups) || iscellstr(pups)
        ids = reshape(string(pups), [], 1);
        n = numel(ids);
        ids = local_text(ids, n, "subject_id");
        sex = repmat(string(missing), n, 1);
        weight = NaN(n, 1);
    else
        error("CarasLabDB:invalidValue", ...
            "The pups must be their subject ids (text) or a table with a subject_id variable.");
    end
    if n == 0
        error("CarasLabDB:invalidValue", "Give at least one pup.");
    end
    local_refuse(ismissing(ids), "have no subject_id");
    local_refuse(~ismissing(sex) & ~ismember(sex, ["F", "M", "U"]), "have a sex that is not F, M or U");
    local_refuse(~isnan(weight) & ~(isfinite(weight) & weight > 0), ...
        "have a birth_weight_g that is not a positive number");

    items = strings(1, n);
    for i = 1:n
        members = """subject_id"":" + string(jsonencode(ids(i)));
        if ~ismissing(sex(i))
            members = members + ",""sex"":""" + sex(i) + """";
        end
        if ~isnan(weight(i))
            % the shortest decimal that reads back as the same number, as
            % for any number column (jsonencode keeps 15 digits)
            members = members + ",""birth_weight_g"":" + CarasLabDB.sqlLiteral(weight(i));
        end
        items(i) = "{" + members + "}";
    end
    list = "[" + strjoin(items, ",") + "]";
end

function v = local_text(v, n, name)
%LOCAL_TEXT V as a string column of N, missing where blank.
    try
        v = string(v);
    catch
        error("CarasLabDB:invalidValue", "%s must hold text.", name);
    end
    if ~isequal(size(v), [n 1])
        error("CarasLabDB:invalidValue", "%s must be a single column of text.", name);
    end
    v(~ismissing(v) & strip(v) == "") = missing;
end

function local_refuse(bad, problem)
%LOCAL_REFUSE Raise CarasLabDB:invalidValue naming the pups flagged in BAD.
    if any(bad)
        error("CarasLabDB:invalidValue", "Pup(s) %s %s. Nothing was written.", ...
            strjoin(string(reshape(find(bad), 1, [])), ", "), problem);
    end
end
