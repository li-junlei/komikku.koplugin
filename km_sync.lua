local P = require("km_proto")
local S = {}

local function hex(s)
    return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local function key(...)
    local out = {}
    for i = 1, select("#", ...) do
        local s = select(i, ...)
        out[#out + 1] = #s .. ":" .. s
    end
    return table.concat(out)
end

local function chapter(fields)
    local url = assert(P.get(fields, 1, nil, 2), "章节缺少 URL")
    local name = assert(P.get(fields, 2, nil, 2), "章节缺少名称")
    return {
        fields = fields, url = url, name = name,
        key = key(url, name, hex(P.get(fields, 9, "\0\0\0\0", 5))),
        read = P.int(fields, 4) ~= 0, page = P.int(fields, 6),
        version = P.int(fields, 12), order = P.int(fields, 10),
    }
end

function S.decode(bytes, allow_empty)
    local result = { fields = P.parse(bytes), mangas = {}, categories = {} }
    for _, f in ipairs(result.fields) do
        if f.id == 1 then
            assert(f.wire == 2, "无效的书架字段")
            local m = P.parse(f.value)
            local url = assert(P.get(m, 2, nil, 2), "漫画缺少 URL")
            local source = assert(P.get(m, 1, nil, 0), "漫画缺少 source")
            local title = P.get(m, 3, "", 2)
            local item = {
                fields = m, field = f, source = source, url = url, title = title,
                key = key(hex(source), url), favorite = P.int(m, 100, 1) ~= 0,
                categories = P.ints(m, 17), chapters = {},
            }
            for _, cf in ipairs(m) do
                if cf.id == 16 then
                    assert(cf.wire == 2, "无效的章节字段")
                    local c = chapter(P.parse(cf.value))
                    c.field = cf
                    item.chapters[#item.chapters + 1] = c
                end
            end
            result.mangas[#result.mangas + 1] = item
        elseif f.id == 2 then
            assert(f.wire == 2, "无效的分类字段")
            local c = P.parse(f.value)
            result.categories[#result.categories + 1] = {
                name = P.get(c, 1, "", 2), order = P.int(c, 2), hidden = P.int(c, 900) ~= 0,
            }
        end
    end
    assert(allow_empty or #result.mangas > 0, "同步文件没有漫画；请先在手机完整同步书架和章节")
    return result
end

function S.progressKey(m, c) return key(m.key, c.key) end

function S.progress(c, page, total, previous, now)
    assert(page >= 1 and page <= total and page == math.floor(page), "页码越界")
    local base = previous or c
    local read = base.read or page == total
    if base.page == page - 1 and base.read == read then return previous end
    return { page = page - 1, read = read, version = base.version + 1, modified = now or os.time() }
end

function S.merge(bytes, pending, allow_empty)
    local backup, settled, changed = S.decode(bytes, allow_empty), {}, false
    for _, m in ipairs(backup.mangas) do
        local mf, manga_changed = {}, false
        for _, f in ipairs(m.fields) do mf[#mf + 1] = f end
        for _, c in ipairs(m.chapters) do
            local k = S.progressKey(m, c)
            local local_c = pending[k]
            if local_c then
                settled[k] = true
                -- Komikku 1.14.1: higher chapter version wins; ties choose local.
                if local_c.version >= c.version then
                    local cf = P.setint(c.fields, 4, local_c.read and 1 or 0)
                    cf = P.setint(cf, 6, local_c.page)
                    cf = P.setint(cf, 11, local_c.modified)
                    cf = P.setint(cf, 12, local_c.version)
                    local encoded = P.encode(cf)
                    if encoded ~= c.field.value then
                        for i, f in ipairs(mf) do
                            if f == c.field then mf[i] = { id = 16, wire = 2, value = encoded } end
                        end
                        manga_changed = true
                    end
                end
            end
        end
        if manga_changed then
            for i, f in ipairs(backup.fields) do
                if f == m.field then backup.fields[i] = { id = 1, wire = 2, value = P.encode(mf) } end
            end
            changed = true
        end
    end
    return changed and P.encode(backup.fields) or bytes, settled, changed
end

return S
