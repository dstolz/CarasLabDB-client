function t = keyText(t)
%keyText  T with "Ctrl+" read as this computer's modifier: "Cmd+" on macOS, "Ctrl+" elsewhere.
%   The windows take Ctrl and Command alike; what they say names the key a
%   person presses on this computer.
t = string(t);
if ismac
    t = replace(t, "Ctrl+", "Cmd+");
end
end
