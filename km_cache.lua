local F = require("km_files")
local K = require("km_komga")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local C = {}
C.__index = C

function C.new(root, config)
    util.makePath(root)
    return setmetatable({ root = root, config = config }, C)
end

function C:directory(address)
    local seen = {}
    while self.address_aliases and self.address_aliases[address] and not seen[address] do
        seen[address] = true; address = self.address_aliases[address]
    end
    local hash = require("ffi/sha2").md5((self.config.komga_url or "") .. "\0"
        .. (self.config.komga_user or "") .. "\0" .. address)
    return self.root .. "/" .. hash
end

function C:manifest(address)
    local dir = self:directory(address)
    local bytes = F.read(dir .. "/chapter.kmk")
    if bytes then
        local ok, m = pcall(require("json").decode, bytes)
        assert(ok and type(m) == "table" and type(m.address) == "string"
            and self:directory(m.address) == dir and type(m.pages) == "table"
            and #m.pages > 0, "本地章节清单损坏，请删除该章节下载后重试")
        return m, dir
    end
    local m = { address = address, pages = K.pages(self.config, address) }
    util.makePath(dir)
    F.write(dir .. "/chapter.kmk", require("json").encode(m))
    return m, dir
end

function C:pagePath(dir, page) return dir .. string.format("/%05d.png", page) end

function C:hasPage(dir, page)
    local n = lfs.attributes(self:pagePath(dir, page), "size")
    return n and n > 0
end

function C:ensure(m, dir, page)
    assert(m.pages[page], "页面索引越界")
    local path = self:pagePath(dir, page)
    if not self:hasPage(dir, page) then
        K.downloadPage(self.config, m.address, m.pages[page], path)
        if not F.read(dir .. "/offline") then self:evict(dir) end
    end
    lfs.touch(path)
    return path
end

function C:isOffline(dir, count)
    if not F.read(dir .. "/offline") then return false end
    for page = 1, count do if not self:hasPage(dir, page) then return false end end
    return true
end

function C:download(m, dir)
    -- Pin before downloading so cache eviction cannot remove a partly completed offline download.
    F.write(dir .. "/offline", "requested\n")
    for page = 1, #m.pages do self:ensure(m, dir, page) end
    for page = 1, #m.pages do
        assert(self:hasPage(dir,page), "下载不完整，请继续下载本章")
    end
    F.write(dir .. "/offline", "complete\n")
end

function C:downloadProgress(m, dir, cursor)
    -- The worker fills holes in ascending order. Only recheck the first hole.
    cursor = cursor or {}
    if not cursor.missing then
        cursor.missing, cursor.index = {}, 1
        for page=1,#m.pages do
            if not self:hasPage(dir,page) then table.insert(cursor.missing,page) end
        end
    end
    local list = cursor.missing
    while list[cursor.index] and self:hasPage(dir,list[cursor.index]) do
        cursor.index=cursor.index+1
    end
    local current=list[cursor.index]
    local bytes=current and lfs.attributes(self:pagePath(dir,current)..".part","size") or 0
    return #m.pages-#list+cursor.index-1, #m.pages, current, bytes
end

function C:stopPrefetch()
    self.pending_window=nil
    if self.pid then
        local ffiutil = require("ffi/util")
        local pid = self.pid
        local dir = self.prefetch_dir
        local function cleanup()
            if dir and lfs.attributes(dir, "mode") == "directory" then
                for name in lfs.dir(dir) do
                    local suffix = ".prefetch-" .. pid
                    if name:sub(-#suffix) == suffix or name:sub(-#(suffix .. ".part")) == suffix .. ".part"
                        or name:sub(-#(suffix .. ".total")) == suffix .. ".total"
                        or name:sub(-#(suffix .. ".total.tmp")) == suffix .. ".total.tmp" then
                        os.remove(dir .. "/" .. name)
                    end
                end
            end
        end
        if not ffiutil.isSubProcessDone(pid) then
            ffiutil.terminateSubProcess(pid)
            local reap
            reap = function()
                if not ffiutil.isSubProcessDone(pid) then require("ui/uimanager"):scheduleIn(1, reap) else cleanup() end
            end
            require("ui/uimanager"):scheduleIn(0.5, reap)
        else cleanup() end
        self.pid = nil
        self.prefetch_dir = nil
        self.prefetch_pages = nil
        self.prefetch_order = nil
        require("ui/uimanager"):allowStandby()
    end
    if self.poll then require("ui/uimanager"):unschedule(self.poll); self.poll = nil end
end

function C:window(dir,current,now,free)
    local prev=self.last_turn
    if prev and prev.dir==dir and prev.page==current then return prev end
    local step,fast=1,0
    if prev and prev.dir==dir and math.abs(current-prev.page)==1 and now-prev.time<30 then
        step=current-prev.page
        if step==prev.step and now-prev.time<=1.5 then fast=prev.fast+1 end
    end
    local count=step<0 and 2 or fast>=2 and 6 or (self.slow_until or 0)>now and 5 or 3
    if not free then count=math.min(count,2)
    elseif free<180 then count=free<96 and 0 or 1 end
    self.last_turn={dir=dir,page=current,time=now,step=step,fast=fast,count=count}
    return self.last_turn
end

function C:fillWindow(m,dir,w)
    if not require("ui/network/manager"):isConnected() then return end
    local pages = {}
    for i=1,w.count do
        local page=w.page+i*w.step
        if not m.pages[page] then break end
        if not self:hasPage(dir, page) then pages[#pages + 1] = page end
    end
    if self.pid then
        if self.next_dir and self.prefetch_dir==self.next_dir and not pages[1] then return end
        if self.prefetch_dir==dir and pages[1] and self.prefetch_pages[pages[1]] then
            self.pending_window=function() self:fillWindow(m,dir,w) end
            return
        end
        self:stopPrefetch()
    end
    if #pages == 0 then return end
    return self:startPages(m, dir, pages)
end

function C:prefetch(m,dir,current)
    local w=self:window(dir,current,require("socket").gettime(),require("km_image").memory())
    self:fillWindow(m,dir,w)
    return w.step
end

function C:startPages(m, dir, pages, replace)
    self:stopPrefetch()
    local ffiutil = require("ffi/util")
    local ui = require("ui/uimanager")
    for _, page in ipairs(pages) do os.remove(dir .. string.format("/%05d.error",page)) end
    local pid = ffiutil.runInSubProcess(function(child_pid)
        for _, page in ipairs(pages) do
            local path = self:pagePath(dir, page)
            local tmp = path .. ".prefetch-" .. child_pid
            if replace or not self:hasPage(dir, page) then
                local ok, err = pcall(function()
                    K.downloadPage(self.config, m.address, m.pages[page], tmp)
                    if replace then require("km_image").validate(tmp,page) end
                    assert(os.rename(tmp,path),"页面替换失败，请检查存储空间")
                end)
                if not ok then
                    F.write(dir .. string.format("/%05d.error",page),tostring(err):gsub("^.-:%d+: ",""))
                    os.remove(tmp);os.remove(tmp .. ".part"); os.remove(tmp .. ".total"); break
                end
            end
        end
    end, false)
    if not pid then return end
    self.pid = pid
    self.prefetch_dir = dir
    self.prefetch_pages = {}
    self.prefetch_order = pages
    local started=os.time()
    for _, page in ipairs(pages) do self.prefetch_pages[page] = true end
    ui:preventStandby()
    self.poll = function()
        if self.pid~=pid then return end
        if ffiutil.isSubProcessDone(pid) then
            self.pid, self.poll, self.prefetch_pages, self.prefetch_order = nil, nil, nil, nil
            self.prefetch_dir = nil
            ui:allowStandby()
            self:requestEviction(dir)
            local pending=self.pending_window
            self.pending_window=nil
            if os.time()-started>=#pages*3 then self.slow_until=os.time()+45 end
            if pending and self:hasPage(dir,pages[#pages]) then pending() end
        else ui:scheduleIn(0.5, self.poll) end
    end
    ui:scheduleIn(0.5, self.poll)
    return true
end

function C:pageError(dir, page) return F.read(dir .. string.format("/%05d.error",page)) end

function C:pageProgress(dir, page, replace)
    local path = self:pagePath(dir, page)
    if (not replace or (not self.pid and not self:pageError(dir,page))) and self:hasPage(dir, page) then
        local size = lfs.attributes(path, "size")
        return size, size, true
    end
    if self.pid and self.prefetch_dir == dir and self.prefetch_pages and self.prefetch_pages[page] then
        path = path .. ".prefetch-" .. self.pid
    end
    return lfs.attributes(path .. ".part", "size") or 0, tonumber(F.read(path .. ".total")), false
end

function C:entries(metadata, step)
    local entries = {}
    for name in lfs.dir(self.root) do
        if step then step() end
        local dir = self.root .. "/" .. name
        if name:match("^%x+$") and lfs.attributes(dir, "mode") == "directory" then
            local entry = { dir = dir, bytes = 0, done = 0, time = 0, offline = F.read(dir .. "/offline") ~= nil }
            local bytes = metadata ~= false and F.read(dir .. "/chapter.kmk")
            if bytes then
                local ok, manifest = pcall(require("json").decode, bytes)
                if ok and type(manifest) == "table" then entry.manifest = manifest end
            end
            if metadata ~= false or not entry.offline then
            for file in lfs.dir(dir) do
                if step then step() end
                local a = lfs.attributes(dir .. "/" .. file)
                if a and a.mode == "file" then
                    entry.bytes = entry.bytes + a.size
                    if file:match("^%d+%.png$") and a.size > 0 then
                        entry.done = entry.done + 1
                        entry.time = math.max(entry.time, a.modification or 0)
                    end
                end
            end
            end
            entry.time = tonumber(F.read(dir .. "/read-order")) or entry.time
            -- KOReader can leave chapter.sdr behind after page eviction.
            -- Keep manifests for maintenance, but ignore directories with no files.
            if entry.offline or entry.bytes>0 then entries[#entries + 1] = entry end
        end
    end
    table.sort(entries, function(a, b) if a.time == b.time then return a.dir < b.dir end; return a.time < b.time end)
    return entries
end

function C:markRead(dir)
    F.write(dir .. "/read-order", string.format("%.6f", require("socket").gettime()))
end

function C:evict(protected, step)
    local limit = tonumber(self.config.online_cache_limit_mb) or 128
    if limit <= 0 then return end
    local entries, size = self:entries(false, step), 0
    for _, e in ipairs(entries) do if not e.offline then size = size + e.bytes end end
    for _, e in ipairs(entries) do
        if size <= limit * 1024 * 1024 then break end
        if not e.offline and not F.read(e.dir .. "/offline") and e.dir ~= protected and e.dir ~= self.active_dir
            and e.dir ~= self.prefetch_dir and e.dir ~= self.next_dir and e.dir ~= self.opening_dir and e.dir ~= self.download_dir then
            self:removeDir(e.dir, step); size = size - e.bytes
        end
    end
end

-- Yield between filesystem operations so a large cache cannot monopolize the event loop.
function C:runBatched(task, after)
    local ui = require("ui/uimanager")
    local count = 0
    local co = coroutine.create(function()
        return task(function()
            count = count + 1
            if count % 24 == 0 then coroutine.yield() end
        end)
    end)
    local poll
    poll = function()
        local ok, value = coroutine.resume(co)
        if not ok or coroutine.status(co) == "dead" then
            if after then after(ok, value) end
        else ui:scheduleIn(0.02, poll) end
    end
    ui:scheduleIn(0, poll)
end

function C:requestEviction(protected)
    if self.evicting then return end
    self.evicting = true
    self:runBatched(function(step) self:evict(protected, step) end, function(ok, err)
        self.evicting = nil
        self.maintenance_error = not ok and tostring(err) or nil
    end)
end

function C:remove(address)
    return self:removeDir(self:directory(address))
end

function C:removeDir(dir, step, allow_offline)
    assert(dir:sub(1, #self.root + 1) == self.root .. "/" and dir:sub(#self.root + 2):match("^%x+$"), "无效缓存目录")
    assert(dir ~= self.active_dir and dir ~= self.next_dir and dir ~= self.opening_dir and dir ~= self.download_dir, "当前章节正在阅读或预取")
    if dir == self.prefetch_dir then self:stopPrefetch() end
    if lfs.attributes(dir, "mode") ~= "directory" then return end
    for name in lfs.dir(dir) do
        if step then step() end
        assert(dir ~= self.active_dir and dir ~= self.next_dir and dir ~= self.opening_dir and dir ~= self.download_dir and not (step and not allow_offline and F.read(dir .. "/offline")), "缓存状态已变化，暂停清理")
        if name:match("^%d+%.png") or name:match("^%d+%.error$") or name == "offline" or name == "chapter.kmk" or name == "read-order" then
            assert(os.remove(dir .. "/" .. name), "删除下载失败")
        end
    end
    os.remove(dir)
end

return C
