function h = hostName()
%hostName  This computer's name (text), "" when it cannot be found.
%   COMPUTERNAME (Windows), else HOSTNAME, else Java's name of the local
%   host, else what the command hostname prints (macOS sets no variable for
%   it). Found once per MATLAB: Java's lookup can take seconds on macOS.
persistent known
if ~isempty(known)
    h = known;
    return
end
h = string(getenv("COMPUTERNAME"));
if h == ""
    h = string(getenv("HOSTNAME"));
end
if h == ""
    try
        h = strtrim(string(char(java.net.InetAddress.getLocalHost().getHostName())));
    catch
        h = "";
    end
end
if h == ""
    try
        [st, out] = system('hostname');
        if st == 0
            h = strtrim(string(out));
        end
    catch
        h = "";
    end
end
if ismissing(h)
    h = "";
end
known = h;
end
