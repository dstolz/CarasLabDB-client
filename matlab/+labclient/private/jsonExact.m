function txt = jsonExact(v)
%jsonExact  V as JSON text: what jsonencode writes, except that a double keeps every digit.
%   jsonencode writes a double with 15 significant digits, so 2/3 would be
%   kept as 0.666666666666667, which is another number. Here a double that
%   15 digits do not write exactly is written with the shortest decimal that
%   reads back as the same double (16 or 17 digits: 0.6666666666666666), as
%   CarasLabDB.recordEvent and the Python and R clients write it.
%
%   Everything else is jsonencode's text, byte for byte: for a value with no
%   such number the result IS jsonencode(V), so the text of a record without
%   one, and its digest, are what they always were.
%
%   How: each such number is replaced by a marker text before jsonencode
%   runs, and the marker (with its quotes) by the number's digits after it.
%   The doubles looked at are the scalars, and the elements of a vector or
%   a matrix of at most 10000 elements, wherever they sit in scalar structs,
%   struct arrays and cells. A number anywhere else (a larger array, an
%   array of more dimensions, a single, a table, a containers.Map) is left
%   as jsonencode writes it, and so is a number whose digits jsondecode
%   would not read back as the same double (a bundle is read with it). If
%   anything here fails, or the result does not read back as the value
%   jsonencode's text reads back as, the text is jsonencode's: a capture
%   never fails, and is never changed, for this.
%
%   Private to the package, so it needs nothing outside itself.

arguments
    v
end

plain = string(jsonencode(v));
txt = plain;
try
    base = "CLBn";                       % a marker's start: a text V does not hold
    while contains(plain, base)
        base = base + "n";
    end
    [w, numbers] = mark(v, base, strings(1, 0));
    if isempty(numbers)
        return
    end
    marked = jsonencode(w);
    [tok, parts] = regexp(marked, char("""" + base + "(\d+)E"""), 'tokens', 'split');
    if numel(tok) ~= numel(numbers)
        return
    end
    pieces = cell(1, 2 * numel(tok) + 1);
    pieces(1:2:end) = parts;
    seen = false(1, numel(numbers));
    for k = 1:numel(tok)
        n = str2double(tok{k}{1});
        if isnan(n) || n < 1 || n > numel(numbers) || seen(n)
            return
        end
        seen(n) = true;
        pieces{2 * k} = char(numbers(n));
    end
    exact = string([pieces{:}]);
    % Read back, it is the value the plain text reads back as (to the 15
    % digits jsonencode writes): only those numbers' digits were changed.
    if isequal(jsonencode(jsondecode(char(exact))), jsonencode(jsondecode(char(plain))))
        txt = exact;
    end
catch
    txt = plain;
end
end

function [v, numbers] = mark(v, base, numbers)
%mark  V with each double that 15 digits do not write exactly replaced by a marker text; NUMBERS their digits, in order.
if isa(v, "double")
    if issparse(v) || ~isreal(v) || isempty(v)
        return
    end
    if isscalar(v)
        if inexact(v)
            [t, ok] = digitsOf(v);
            if ok
                numbers(end + 1) = t;
                v = marker(base, numel(numbers));
            end
        end
    elseif ismatrix(v) && numel(v) <= 10000
        bad = inexact(v);
        if ~any(bad(:))
            return
        end
        c = num2cell(v);
        any_ = false;
        for k = reshape(find(bad), 1, [])
            [t, ok] = digitsOf(v(k));
            if ~ok
                continue
            end
            numbers(end + 1) = t; %#ok<AGROW>
            c{k} = marker(base, numel(numbers));
            any_ = true;
        end
        if ~any_
            return
        end
        if isvector(v)
            v = reshape(c, 1, []);       % a vector is one JSON list, as a row of cells is
        else
            rows = cell(1, size(c, 1));  % a matrix is a list of its rows
            for r = 1:size(c, 1)
                rows{r} = c(r, :);
            end
            v = rows;
        end
    end
elseif isstruct(v)
    f = fieldnames(v);
    for k = 1:numel(v)
        for j = 1:numel(f)
            [v(k).(f{j}), numbers] = mark(v(k).(f{j}), base, numbers);
        end
    end
elseif iscell(v)
    for k = 1:numel(v)
        [v{k}, numbers] = mark(v{k}, base, numbers);
    end
end
end

function tf = inexact(x)
%inexact  True where 15 significant digits (what jsonencode writes) do not read back as the double X.
t = compose("%.15g", x(:));
tf = reshape(isfinite(x(:)) & str2double(t) ~= x(:), size(x));
end

function [t, ok] = digitsOf(x)
%digitsOf  The shortest decimal (16 or 17 significant digits) that reads back as the double X; OK when jsondecode reads it so.
%   A bundle is read with jsondecode: digits it would not read back as X
%   itself are not written (the number then stays as jsonencode writes it),
%   so a record read from its file and written again is the same text.
t = string(sprintf("%.16g", x));
if str2double(t) ~= x
    t = string(sprintf("%.17g", x));
end
ok = isequal(jsondecode(char(t)), x);
end

function m = marker(base, n)
%marker  The text that stands for number N until jsonencode has run.
m = base + string(sprintf("%07d", n)) + "E";
end
