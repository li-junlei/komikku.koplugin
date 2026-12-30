-- Single local snapshot. Never serialize widgets, worker functions or credentials.
local App=require("km_app")
local F=require("km_files")
local buffer=require("string.buffer")
local O={}

function O.library(s)
    if not s.result then return end
    local o={kind="library",filters=s.filters,view=App.config.library_view,
        page=s.result.page,inner=s.list_menu and s.list_menu.page}
    if s.random then
        local r=s.random
        o.random={filters=r.filters,items=r.items,blocks=r.blocks,total=r.total,
            fixed=r.fixed,size=r.size}
    else o.result=s.result end
    return o
end

function O.shelf(category,page)
    return {kind="shelf",category=category,page=page,view=App.config.shelf_view,
        filters=App.config.shelf_filter}
end

function O.save(m,o)
    local path=App.root.."/last-browser.bin"
    o.account=App.cache:directory("last-browser")
    o.book=m.key
    local ok=pcall(function() F.write(path,buffer.encode(o)) end)
    if not ok then os.remove(path) end
    return ok
end

function O.read(m)
    if not App.root then return end
    local bytes=F.read(App.root.."/last-browser.bin")
    if not bytes then return end
    local ok,o=pcall(buffer.decode,bytes)
    if not ok or type(o)~="table" or o.account~=App.cache:directory("last-browser") then return end
    if o.book~=m.key then
        local linked=App:find(o.book)
        if not linked or linked.key~=m.key then return end
    end
    return o
end

function O.restore(owner,o,worker)
    if o and o.kind=="library" then
        local library=require("km_library")
        local state={owner=owner,worker=worker,filters=o.filters,query=library.query(o.filters),result=o.result}
        if o.random then
            local r=setmetatable(o.random,require("km_random"))
            r.seen={}
            for _,item in ipairs(r.items) do r.seen[item.id]=true end
            state.random=r
            state.result=r:page(o.page,o.view=="covers" and 6 or 50)
        end
        if state.result then
            App.config.library_view,App.config.library_filters=o.view,o.filters
            library.render(state)
            if state.list_menu and o.inner then state.list_menu:onGotoPage(math.min(o.inner,state.list_menu.page_num)) end
            return
        end
    elseif o and o.kind=="storage" then
        return require("km_storage").show(owner,o.offline,nil,nil,o.page)
    elseif o and o.kind=="shelf" then
        App.config.shelf_view,App.config.shelf_filter=o.view,o.filters
        return owner:shelf(o.category,o.page)
    end
    owner:shelf()
end

return O
