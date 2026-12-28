local F = require("km_files")
local Sync = require("km_sync")
local A = {}

function A.migrateConfig(c)
    local changed=c.comic_degray~=nil or c.library_source~=nil
    c.comic_degray,c.library_source=nil,nil
    local f=c.library_filters
    if f and f.unread~=nil then
        -- The old "unread" checkbox included partially read books.
        if f.unread then f.unread_only,f.in_progress=true,true end
        f.unread=nil
        changed=true
    end
    return changed
end

function A:init()
    if self.root then return end
    self.root = require("datastorage"):getFullDataDir() .. "/komikku"
    require("util").makePath(self.root)
    self.settings = require("luasettings"):open(require("datastorage"):getSettingsDir() .. "/komikku.lua")
    self.config = self.settings.data
    if A.migrateConfig(self.config) then self:saveConfig() end
    self.state = require("luasettings"):open(self.root .. "/progress.lua").data
    self.state.pending = self.state.pending or {}
    self.state.local_progress = self.state.local_progress or {}
    self.state.positions = self.state.positions or {}
    self.state.shelf_changes = self.state.shelf_changes or {}
    self.state.shelf_links = self.state.shelf_links or {}
    self.state.category_changes = self.state.category_changes or {}
    self.cache = require("km_cache").new(self.root .. "/chapters", self.config)
    self.state.cache_addresses = self.state.cache_addresses or {}
    self.cache.address_aliases = self.state.cache_addresses
    require("km_history").install(self.cache.root)
    self:reloadShelf()
    local catalog = F.read(self.root .. "/catalog.proto")
    if catalog then
        local ok, value = pcall(Sync.decode, catalog)
        if ok then self.catalog = value end
    end
    self:replayProgress()
    if not self.state.last_sync then
        for _, c in ipairs(self.shelf.categories) do self.state.category_changes[c.name] = true end
    end
end

function A:saveState()
    local dump = require("dump")
    F.write(self.root .. "/progress.lua", "return " .. dump(self.state, nil, true) .. "\n")
    F.write(self.root .. "/current-progress.lua", "")
    self.journal_key = nil
end

-- One small durable record between full checkpoints; never rewrite the whole history on a page turn.
function A:replayProgress()
    local bytes = F.read(self.root .. "/current-progress.lua")
    if not bytes or bytes == "" then return end
    local chunk = loadstring(bytes)
    if not chunk then
        F.write(self.root .. "/progress-corrupt-" .. os.time() .. ".lua",bytes)
        self.progress_error = "最近一页的进度记录损坏，已另存原文件"; return
    end
    setfenv(chunk, {})
    local ok, r = pcall(chunk)
    if not ok or type(r) ~= "table" or type(r.key) ~= "string" or type(r.position) ~= "table"
        or type(r.last) ~= "table" or type(r.last.manga) ~= "string" or type(r.last.chapter) ~= "string"
        or type(r.position.page) ~= "number" or r.position.page < 1 or r.position.page ~= math.floor(r.position.page)
        or type(r.position.time) ~= "number" or (r.bucket ~= "pending" and r.bucket ~= "local_progress")
        or (r.progress and (type(r.progress) ~= "table" or type(r.progress.page) ~= "number"
            or type(r.progress.version) ~= "number" or type(r.progress.read) ~= "boolean"
            or type(r.progress.modified) ~= "number")) then
        F.write(self.root .. "/progress-corrupt-" .. os.time() .. ".lua",bytes)
        self.progress_error = "最近一页的进度记录损坏，已另存原文件"; return
    end
    local m,c = self:find(r.last.manga,r.last.chapter)
    if c then r.key = Sync.progressKey(m,c);r.last={manga=m.key,chapter=c.key} end
    local previous = self.state[r.bucket][r.key]
    if r.progress and (not previous or previous.version <= r.progress.version) then self.state[r.bucket][r.key] = r.progress end
    self.state.positions[r.key], self.state.last = r.position, r.last
    self.journal_key = r.key
end

function A:writeShelf(bytes)
    assert(not self.shelf_error, "书架需要恢复，请到设置中的书架恢复操作")
    Sync.decode(bytes, true)
    local old = F.read(self.root .. "/shelf.proto")
    if old and pcall(Sync.decode, old, true) then F.write(self.root .. "/shelf.proto.bak", old) end
    F.write(self.root .. "/shelf.proto", bytes)
end

function A:restoreShelf()
    local backup = F.read(self.root .. "/shelf.proto.bak")
    assert(backup, "没有可恢复的书架备份。原文件仍保留，请从设备备份恢复。")
    Sync.decode(backup, true)
    local broken = F.read(self.root .. "/shelf.proto")
    if broken then F.write(self.root .. "/shelf-corrupt-" .. os.time() .. ".proto", broken) end
    F.write(self.root .. "/shelf.proto", backup)
    self.shelf_error = nil
    return self:reloadShelf()
end

function A:saveConfig()
    F.write(self.settings.file, "return " .. require("dump")(self.config, nil, true) .. "\n")
end

function A:sync(worker)
    assert(not self.shelf_error, "书架需要恢复，请先到设置中的书架恢复操作")
    self:saveState()
    local Http = require("km_http")
    local address = Http.webdavUrl(self.config)
    local pending = {}
    for k, p in pairs(self.state.pending) do pending[k] = p end
    for k, p in pairs(self.state.local_progress) do
        if not pending[k] or pending[k].version < p.version then pending[k] = p end
    end
    local shelf = self:reloadShelf()
    assert(not self.shelf_error, "书架需要恢复，请先到设置中的书架恢复操作")
    local result, failure = worker(function()
        return require("km_bookshelf").exchange(function(method, url, body, headers)
            return Http.request(self.config, "webdav", method, url, body, headers)
        end, address, shelf, pending, self.state.shelf_changes or {}, self.config, function(remote)
            F.write(self.root .. "/remote-before-write.proto", remote)
        end, self.state.category_changes)
    end)
    if not result then error(failure or "同步已取消，设备数据已保留") end
    local P = require("km_proto")
    local replacements, catalog_fields = {}, {}
    for _, link in pairs(result.links) do replacements[link.manga] = true end
    for _, m in ipairs(self.catalog and self.catalog.mangas or {}) do
        if not result.links[m.key] and not replacements[m.key] then
            catalog_fields[#catalog_fields+1] = {id=1,wire=2,value=P.encode(m.fields)}
        end
    end
    for _, m in ipairs(Sync.decode(result.bytes, true).mangas) do
        if replacements[m.key] then catalog_fields[#catalog_fields+1] = m.field end
    end
    local catalog_bytes = P.encode(catalog_fields)
    F.write(self.root .. "/catalog.proto", catalog_bytes)
    self.catalog = Sync.decode(catalog_bytes, true)
    self.state.catalog_origin = (self.config.komga_url or "") .. "\0" .. (self.config.komga_user or "")
    self.state.shelf_links = self.state.shelf_links or {}
    for k, link in pairs(result.links) do
        if k ~= link.manga then self.state.shelf_links[k] = link end
        for old_c, new_c in pairs(link.chapters) do
            if old_c ~= new_c then self.state.shelf_links[k] = link end
        end
    end
    self.state.cache_addresses = self.state.cache_addresses or {}
    for k, link in pairs(result.links) do
        for address, old in pairs(link.addresses) do
            local seen = {}
            while self.state.cache_addresses[old] and not seen[old] do
                seen[old] = true; old = self.state.cache_addresses[old]
            end
            if address ~= old then self.state.cache_addresses[address] = old end
        end
    end
    self.cache.address_aliases = self.state.cache_addresses
    -- Persist identity redirects before replacing the shelf, so old downloaded manifests still resolve after a restart.
    self:saveState()
    self:writeShelf(result.bytes)
    for k in pairs(result.settled) do
        for _, values in ipairs({self.state.pending, self.state.local_progress}) do
            if values[k] and values[k].version <= pending[k].version then values[k] = nil end
        end
    end
    self.state.shelf_changes = self.state.shelf_changes or {}
    for k in pairs(result.changes) do self.state.shelf_changes[k] = nil end
    for k, link in pairs(result.links) do
        for old_c, new_c in pairs(link.chapters) do
            local old = Sync.progressKey({key=k}, {key=old_c})
            local new = Sync.progressKey({key=link.manga}, {key=new_c})
            if old ~= new then
                self.state.positions[new] = self.state.positions[old] or self.state.positions[new]
                for _, values in ipairs({self.state.pending, self.state.local_progress}) do
                    if values[old] then
                        if not values[new] or values[new].version <= values[old].version then values[new] = values[old] end
                        values[old] = nil
                    end
                end
            end
        end
    end
    self.cache.address_aliases = self.state.cache_addresses
    self.state.category_changes = {}
    self.state.sync_error = nil
    self.state.sync_unmatched = result.unmatched or {}
    self.state.last_sync = os.time()
    self:saveState()
    self:reloadShelf()
    return result.bytes
end

function A:reloadShelf()
    local bytes = F.read(self.root .. "/shelf.proto")
    -- Compare contents, not FAT timestamps: two writes may share size and time.
    if bytes and bytes == self.shelf_bytes and self.shelf and not self.shelf_error then
        return self.shelf
    end
    local ok, shelf = pcall(Sync.decode, bytes or "", true)
    if not bytes and F.read(self.root .. "/shelf.proto.bak") then ok = false end
    if ok then self.shelf = shelf; self.shelf_error = nil; self.shelf_bytes = bytes
    else
        self.shelf_error = "书架文件损坏；原文件已保留，请在设置中恢复书架"
        local backup = F.read(self.root .. "/shelf.proto.bak")
        local valid, previous = pcall(Sync.decode, backup or "", true)
        self.shelf = self.shelf or (valid and previous) or Sync.decode("", true)
    end
    local C = require("km_catalog")
    local mangas = {}
    for _, m in ipairs(self.shelf.mangas) do
        if C.isKomga(m) then mangas[#mangas+1] = m end
    end
    self.shelf.mangas = mangas
    return self.shelf
end

function A:current(m, c)
    local k = Sync.progressKey(m, c)
    local p = self.state.pending[k]
    local local_p = self.state.local_progress and self.state.local_progress[k]
    if local_p and (not p or local_p.version > p.version) then p = local_p end
    return p and p.version >= c.version and p or c
end

function A:record(m, c, page, total, dir)
    if not self.cache:hasPage(dir, page) then return end
    local fresh_m, fresh_c = self:find(m.key, c.key)
    if fresh_c then m, c = fresh_m, fresh_c end
    local k = Sync.progressKey(m, c)
    self.state.local_progress = self.state.local_progress or {}
    local target = m.favorite and self.state.pending or self.state.local_progress
    local previous, local_p = self.state.pending[k], self.state.local_progress[k]
    if local_p and (not previous or local_p.version > previous.version) then previous = local_p end
    if previous and previous.version < c.version then previous = nil end
    local p = Sync.progress(c, page, total, previous)
    local position = self.state.positions[k]
    if position and position.page == page and self.state.last and self.state.last.manga == m.key
        and self.state.last.chapter == c.key and p == previous then return end
    if self.journal_key and self.journal_key ~= k then self:saveState() end
    if p then target[k] = p end
    self.state.positions[k] = { page = page, time = os.time() }
    self.state.last = { manga = m.key, chapter = c.key }
    F.write(self.root .. "/current-progress.lua", "return " .. require("dump")({key=k,
        bucket=m.favorite and "pending" or "local_progress", progress=p,
        position=self.state.positions[k], last=self.state.last}, nil, true) .. "\n")
    self.journal_key = k
end

function A:allMangas()
    local origin = (self.config and self.config.komga_url or "") .. "\0" .. (self.config and self.config.komga_user or "")
    local result, seen = {}, {}
    for _, list in ipairs({ self.shelf or {}, self.state.catalog_origin == origin and self.catalog or {} }) do
        for _, m in ipairs(list.mangas or {}) do
            local link = (self.state.shelf_links or {})[m.key]
            if not seen[m.key] and (list == self.shelf or not link or link.manga == m.key) then
                result[#result + 1] = m; seen[m.key] = true
            end
        end
    end
    return result
end

function A:find(mkey, ckey)
    local visited = {}
    while (self.state.shelf_links or {})[mkey] and not visited[mkey] do
        visited[mkey] = true
        local link = self.state.shelf_links[mkey]
        mkey, ckey = link.manga, ckey and (link.chapters[ckey] or ckey)
    end
    local origin = (self.config and self.config.komga_url or "") .. "\0" .. (self.config and self.config.komga_user or "")
    local function lookup(list)
        if not list then return end
        if not list.by_key then
            list.by_key = {}
            for _, m in ipairs(list.mangas or {}) do
                if not list.by_key[m.key] then list.by_key[m.key] = m end
            end
        end
        local m = list.by_key[mkey]
        if not m or not ckey then return m end
        if not m.by_chapter then
            m.by_chapter = {}
            for _,c in ipairs(m.chapters) do m.by_chapter[c.key] = c end
        end
        if m.by_chapter[ckey] then return m,m.by_chapter[ckey] end
    end
    local m,c = lookup(self.shelf)
    if m then return m,c end
    if self.state.catalog_origin == origin then return lookup(self.catalog) end
end

function A:remember(manga)
    local P = require("km_proto")
    local origin = (self.config.komga_url or "") .. "\0" .. (self.config.komga_user or "")
    local fields = {}
    if self.state.catalog_origin == origin then
        for _, m in ipairs(self.catalog and self.catalog.mangas or {}) do
            if m.key ~= manga.key then fields[#fields + 1] = {id=1,wire=2,value=P.encode(m.fields)} end
        end
    end
    fields[#fields + 1] = {id=1,wire=2,value=P.encode(manga.fields)}
    local bytes = P.encode(fields)
    F.write(self.root .. "/catalog.proto", bytes)
    self.catalog = Sync.decode(bytes)
    self.state.catalog_origin = origin
    self:saveState()
    local existing = self:find(manga.key)
    if existing and existing.favorite then
        local fields = manga.fields
        for _, id in ipairs({100,109,13,106,107}) do fields = P.setint(fields, id, P.int(existing.fields,id)) end
        for _, f in ipairs(existing.fields) do if f.id == 17 then fields[#fields+1] = f end end
        local by_url = {}
        for _,c in ipairs(existing.chapters) do by_url[c.url] = c end
        -- Keep synced chapter names and versions when refreshing the Komga chapter list.
        for i, f in ipairs(fields) do
            if f.id == 16 then
                local url = P.get(P.parse(f.value),1,nil,2)
                local c = by_url[url]
                if c then
                    local fresh = P.parse(f.value)
                    fields[i] = {id=16,wire=2,value=P.encode(P.setint(c.fields,10,P.int(fresh,10)))}
                end
            end
        end
        self:storeManga(Sync.decode(P.encode({{id=1,wire=2,value=P.encode(fields)}})).mangas[1])
    end
end

function A:storeManga(manga)
    local P = require("km_proto")
    local shelf = self:reloadShelf()
    local fields, found = {}, false
    local old
    for _, m in ipairs(shelf.mangas) do if m.key == manga.key then old = m end end
    for _, f in ipairs(shelf.fields) do
        if old and f == old.field then
            fields[#fields+1] = {id=1,wire=2,value=P.encode(manga.fields)}; found = true
        else fields[#fields+1] = f end
    end
    if not found then fields[#fields+1] = {id=1,wire=2,value=P.encode(manga.fields)} end
    self:writeShelf(P.encode(fields))
    self:reloadShelf()
end

function A:setFavorite(manga, favorite, category)
    local P = require("km_proto")
    local existing = self:find(manga.key) or manga
    local fields = P.setint(existing.fields, 100, favorite and 1 or 0)
    fields = P.setint(fields, 109, P.int(existing.fields,109)+1)
    fields = P.setint(fields, 106, os.time())
    fields = P.setint(fields, 107, os.time())
    if favorite and not existing.favorite then fields = P.setint(fields, 13, os.time()*1000) end
    if category ~= nil then
        local valid = category == -1
        for _, c in ipairs(self:reloadShelf().categories) do if c.order == category then valid = true end end
        assert(valid, "分类不存在")
        local out = {}
        for _, f in ipairs(fields) do if f.id ~= 17 then out[#out+1] = f end end
        fields = out
        if category ~= -1 then fields[#fields+1] = {id=17,wire=0,value=P.varint(category)} end
    end
    self.state.shelf_changes = self.state.shelf_changes or {}
    self.state.shelf_changes[existing.key] = true
    self:saveState()
    local saved = Sync.decode(P.encode({{id=1,wire=2,value=P.encode(fields)}})).mangas[1]
    self:storeManga(saved)
    if not favorite then self:remember(saved) end
    return true
end

function A:addToShelf(manga, category)
    return self:setFavorite(manga, true, category)
end

function A:pruneCatalog(entries)
    local keep, fields, removed = {}, {}, 0
    for _, entry in ipairs(entries) do
        local manifest = entry.manifest
        if manifest and manifest.manga_key then
            keep[manifest.manga_key] = true
            local m = self:find(manifest.manga_key); if m then keep[m.key] = true end
        end
    end
    if self.state.last then
        keep[self.state.last.manga] = true
        local m = self:find(self.state.last.manga); if m then keep[m.key] = true end
    end
    for _, m in ipairs(self.catalog and self.catalog.mangas or {}) do
        local retain = keep[m.key] or m.favorite or self.state.shelf_changes[m.key]
        for _, c in ipairs(m.chapters) do
            local key = Sync.progressKey(m,c)
            if c.read or c.page > 0 or self.state.positions[key] or self.state.pending[key]
                or self.state.local_progress[key] then retain = true end
        end
        if retain then fields[#fields+1] = m.field else removed=removed+1 end
    end
    local bytes = require("km_proto").encode(fields)
    F.write(self.root .. "/catalog.proto",bytes)
    self.catalog = Sync.decode(bytes,true)
    return removed
end

function A:addCategory(name)
    local P = require("km_proto")
    name = name:match("^%s*(.-)%s*$")
    assert(name ~= "", "分类名称不能为空")
    local shelf, order = self:reloadShelf(), 0
    for _, c in ipairs(shelf.categories) do
        if c.name == name then return c.order end
        order = math.max(order, c.order+1)
    end
    shelf.fields[#shelf.fields+1] = {id=2,wire=2,value=P.encode({
        {id=1,wire=2,value=name},{id=2,wire=0,value=P.varint(order)}})}
    self:writeShelf(P.encode(shelf.fields))
    self.state.category_changes[name] = true
    self:saveState()
    self:reloadShelf()
    return order
end

return A
