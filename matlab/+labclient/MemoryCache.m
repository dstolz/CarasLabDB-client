classdef MemoryCache < handle
    % labclient.MemoryCache  Values kept in this MATLAB's memory for the local cache (labclient.FileCache).
    %   m = labclient.MemoryCache.instance()        % one per MATLAB
    %   [tf, v] = m.get(key)                        % tf is true when a value is kept for KEY
    %   kept = m.put(key, v, limitBytes)            % false when V is larger than the limit
    %   m.drop(keyPrefix)                           % forget every key that starts with it
    %   m.reset()                                   % forget everything
    %   s = m.status()                              % s.Count, s.Bytes
    %
    %   When the kept values would pass the limit, the least recently used
    %   ones go first. Keys are text. Nothing here reads a file or the database.
    %
    %   See also labclient.FileCache.

    properties (Access = private)
        Items        % containers.Map: key -> struct(Value, Bytes, Use); made by the constructor (a default would be one Map shared by every object)
        Counter (1,1) double = 0
    end

    methods
        function obj = MemoryCache()
            obj.Items = containers.Map('KeyType', 'char', 'ValueType', 'any');
        end
    end

    methods (Static)
        function m = instance()
            %instance  The one labclient.MemoryCache of this MATLAB.
            persistent single
            if isempty(single) || ~isvalid(single)
                single = labclient.MemoryCache();
            end
            m = single;
        end

        function b = defaultLimitBytes()
            %defaultLimitBytes  A quarter of the physical memory (4 GB when it cannot be read).
            %   Windows: memory(); macOS: sysctl hw.memsize (bytes); Linux:
            %   MemTotal of /proc/meminfo (kB).
            total = NaN;
            try
                if ispc
                    [~, sys] = memory;
                    total = double(sys.PhysicalMemory.Total);
                elseif ismac
                    [st, out] = system('/usr/sbin/sysctl -n hw.memsize');
                    if st == 0
                        total = str2double(strtrim(out));
                    end
                else
                    tok = regexp(fileread('/proc/meminfo'), 'MemTotal:\s*(\d+)\s*kB', 'tokens', 'once');
                    if ~isempty(tok)
                        total = str2double(tok{1}) * 1024;
                    end
                end
            catch
                total = NaN;
            end
            if isfinite(total) && total > 0
                b = total / 4;
            else
                b = 4 * 2^30;
            end
        end
    end

    methods
        function [tf, v] = get(obj, key)
            %get  The value kept for KEY (tf true), or [] (tf false). A hit counts as a use.
            key = char(string(key));
            tf = false;
            v = [];
            if ~obj.Items.isKey(key)
                return
            end
            it = obj.Items(key);
            obj.Counter = obj.Counter + 1;
            it.Use = obj.Counter;
            obj.Items(key) = it;
            tf = true;
            v = it.Value;
        end

        function kept = put(obj, key, v, limitBytes)
            %put  Keep V under KEY; false (and nothing kept) when it is larger than LIMITBYTES.
            arguments
                obj
                key
                v
                limitBytes (1,1) double
            end
            key = char(string(key));
            if obj.Items.isKey(key)
                obj.Items.remove(key);
            end
            info = whos('v');
            bytes = double(info.bytes);
            kept = bytes <= limitBytes;
            if ~kept
                return
            end
            while obj.totalBytes() + bytes > limitBytes && obj.Items.Count > 0
                obj.evictOldest();
            end
            obj.Counter = obj.Counter + 1;
            obj.Items(key) = struct("Value", {v}, "Bytes", bytes, "Use", obj.Counter);
        end

        function drop(obj, keyPrefix)
            %drop  Forget every value whose key starts with KEYPREFIX.
            keyPrefix = char(string(keyPrefix));
            ks = obj.Items.keys();
            for k = 1:numel(ks)
                if strncmp(ks{k}, keyPrefix, numel(keyPrefix))
                    obj.Items.remove(ks{k});
                end
            end
        end

        function reset(obj)
            %reset  Forget everything.
            obj.Items = containers.Map('KeyType', 'char', 'ValueType', 'any');
            obj.Counter = 0;
        end

        function s = status(obj)
            %status  How many values are kept (Count) and their size in bytes (Bytes).
            s = struct("Count", double(obj.Items.Count), "Bytes", obj.totalBytes());
        end
    end

    methods (Access = private)
        function n = totalBytes(obj)
            n = 0;
            vs = obj.Items.values();
            for k = 1:numel(vs)
                n = n + vs{k}.Bytes;
            end
        end

        function evictOldest(obj)
            ks = obj.Items.keys();
            vs = obj.Items.values();
            use = inf(1, numel(ks));
            for k = 1:numel(ks)
                use(k) = vs{k}.Use;
            end
            [~, i] = min(use);
            obj.Items.remove(ks{i});
        end
    end
end
