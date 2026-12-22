function text = pJson(v)
%PJSON A MATLAB value as JSON text, every number with all its digits.
%
%   The one JSON encoder of the class: SQLLITERAL sends a struct to a jsonb
%   column through it, and RECORDEVENT and ADDHUSBANDRYBATCH write their
%   records with it. The shapes are jsonencode's: a scalar struct, a
%   containers.Map or a dictionary is an object, a struct array, a cell
%   array, a table (one object per row) and an array of more than one element
%   are lists (a matrix a list of its rows), an empty array is [] and one
%   value is that value. What differs is that nothing is rounded or guessed:
%     * a number is written as SQLLITERAL writes it, the shortest decimal
%       that reads back as the same number of its own class (jsonencode
%       writes 15 digits: 2/3 would become 0.666666666666667), and an
%       integer class from its own digits;
%     * NaN and Inf are refused (CarasLabDB:invalidJson): JSON has neither,
%       and jsonencode would write null;
%     * a datetime is ISO 8601 text with microseconds and its offset, and
%       one without a time zone is refused (CarasLabDB:unzonedTime);
%     * CarasLabDB.jsonText goes in as written;
%     * a missing string is null.
%   A value of a class it does not know (a duration, an object) is refused
%   (CarasLabDB:invalidJson) rather than written as its display.
%
%   See also CARASLABDB, CARASLABDBJSON, JSONENCODE.

    if isa(v, "CarasLabDBJson")
        text = v.Text;
        return
    end
    if isa(v, "missing") || iscategorical(v)
        v = string(v);
    elseif issparse(v)
        v = full(v);
    end

    if isstruct(v) && isscalar(v)
        names = reshape(string(fieldnames(v)), 1, []);
        members = strings(1, numel(names));
        for k = 1:numel(names)
            members(k) = CarasLabDB.pJson(names(k)) + ":" + CarasLabDB.pJson(v.(names(k)));
        end
        text = "{" + strjoin(members, ",") + "}";
    elseif isa(v, "containers.Map") || isa(v, "dictionary")
        text = "{}";
        if isa(v, "dictionary")
            if ~isConfigured(v)
                return      % dictionary() has no keys to ask for
            end
        end
        names = keys(v);
        items = values(v);
        members = strings(1, numel(names));
        for k = 1:numel(names)
            if iscell(names); name = names{k}; else; name = names(k); end
            if iscell(items); item = items{k}; else; item = items(k); end
            if isnumeric(name)
                name = CarasLabDB.sqlLiteral(name);     % a member's name is text
            end
            members(k) = CarasLabDB.pJson(string(name)) + ":" + CarasLabDB.pJson(item);
        end
        text = "{" + strjoin(members, ",") + "}";
    elseif istable(v)
        names = string(v.Properties.VariableNames);
        items = strings(1, height(v));
        for r = 1:height(v)
            members = strings(1, numel(names));
            for k = 1:numel(names)
                column = v.(names(k));
                if iscell(column) && iscolumn(column)
                    value = column{r};
                else
                    value = column(r, :);
                end
                members(k) = CarasLabDB.pJson(names(k)) + ":" + CarasLabDB.pJson(value);
            end
            items(r) = "{" + strjoin(members, ",") + "}";
        end
        text = "[" + strjoin(items, ",") + "]";
    elseif iscell(v) || isstruct(v)
        items = strings(1, numel(v));
        for k = 1:numel(v)
            if iscell(v)
                items(k) = CarasLabDB.pJson(v{k});
            else
                items(k) = CarasLabDB.pJson(v(k));
            end
        end
        text = "[" + strjoin(items, ",") + "]";
    elseif ischar(v) || islogical(v) || isenum(v)
        text = string(jsonencode(v));       % no number in it
    elseif ~(isnumeric(v) || isdatetime(v) || isstring(v))
        error("CarasLabDB:invalidJson", ...
            "A %s cannot be written as JSON. Give a number, text or a struct " + ...
            "(for a duration, the number and its unit).", class(v));
    elseif isempty(v)
        text = "[]";
    elseif ~isscalar(v)
        items = strings(size(v));
        for k = 1:numel(v)
            items(k) = CarasLabDB.pJson(v(k));
        end
        if isvector(v)
            text = "[" + strjoin(reshape(items, 1, []), ",") + "]";
        else
            % the last dimension is the innermost list, as jsonencode nests it
            for d = ndims(v):-1:1
                items = "[" + join(items, ",", d) + "]";
            end
            text = items;
        end
    elseif isstring(v)
        if ismissing(v)
            text = "null";
        else
            text = string(jsonencode(char(v)));
        end
    elseif isdatetime(v)
        if isnat(v)
            error("CarasLabDB:invalidJson", ...
                "NaT cannot be written as JSON. Leave the member out.");
        end
        if isempty(v.TimeZone)
            error("CarasLabDB:unzonedTime", "A time in a JSON value must carry its time zone.");
        end
        v.Format = "yyyy-MM-dd'T'HH:mm:ss.SSSSSSxxx";
        text = """" + string(v) + """";
    else
        if ~isreal(v)
            error("CarasLabDB:invalidJson", "A complex number cannot be written as JSON.");
        end
        if ~isfinite(v)
            error("CarasLabDB:invalidJson", ...
                "NaN and infinite numbers cannot be written as JSON (they would be " + ...
                "stored as null). Leave the member out, or give it as text.");
        end
        text = CarasLabDB.sqlLiteral(v);
    end
end
