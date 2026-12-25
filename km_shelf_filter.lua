local S = {}

function S.select(app, mangas, options, downloads)
    options = options or {}
    local result, times, counts = {}, {}, {}
    local query = (options.search or ""):lower()
    for _, m in ipairs(mangas) do
        local read, recent, downloaded, started = 0, 0, false, false
        for _, c in ipairs(m.chapters) do
            local progress=app:current(m,c)
            if progress.read then read = read+1 end
            if progress.page > 0 and not progress.read then started=true end
            local position = (options.sort == "recent" or options.status == "reading") and app.state.positions[require("km_sync").progressKey(m,c)]
            recent = math.max(recent, position and position.time or 0)
            if downloads and downloads[app.cache:directory(c.url)] then downloaded = true end
        end
        local status = options.status or "all"
        local visible = status == "all" or (status == "unread" and read < #m.chapters)
            or (status == "reading" and (recent > 0 or started) and read < #m.chapters)
            or (status == "read" and #m.chapters > 0 and read == #m.chapters)
            or (status == "downloaded" and downloaded)
        if visible and m.title:lower():find(query,1,true) then
            result[#result+1] = m; times[m.key] = recent; counts[m.key] = read
        end
    end
    if options.sort and options.sort ~= "default" then
        table.sort(result,function(a,b)
            local av,bv
            if options.sort == "recent" then av,bv = times[a.key],times[b.key]
            elseif options.sort == "added" then
                av,bv = require("km_proto").int(a.fields,13),require("km_proto").int(b.fields,13)
            else av,bv = a.title:lower(),b.title:lower() end
            if av == bv then return a.key < b.key end
            if options.sort == "title" then return av < bv end
            return av > bv
        end)
    end
    return result, counts
end

function S.show(owner, category)
    local app, ui = require("km_app"), require("ui/uimanager")
    app.config.shelf_filter = app.config.shelf_filter or {}
    local options = app.config.shelf_filter
    local panel
    local function close() if panel then ui:close(panel); panel=nil end end
    local function apply() app:saveConfig(); close(); owner:shelf(category) end
    local function choose(title, key, choices)
        close()
        local items={}
        for _, choice in ipairs(choices) do
            items[#items+1]={text=(options[key]==choice[1] and "✓ " or "") .. choice[2],callback=function()
                options[key]=choice[1]; apply()
            end}
        end
        panel=owner:menu(title,items)
    end
    panel=owner:menu("书架搜索与筛选",{
        {text="搜索书名", mandatory=options.search or "不限", callback=function()
            local dialog
            dialog=require("ui/widget/inputdialog"):new{title="搜索书架漫画",input=options.search or "",buttons={{
                {text="取消",callback=function() ui:close(dialog) end},
                {text="搜索",callback=function() options.search=dialog:getInputText();ui:close(dialog);apply() end},
            }}}
            ui:show(dialog);dialog:onShowKeyboard()
        end},
        {text="排序",mandatory=({title="名称",recent="最近阅读",added="最近加入"})[options.sort] or "原有顺序",callback=function() choose("书架排序","sort",{
            {"default","原有顺序"},{"title","名称"},{"recent","最近阅读"},{"added","最近加入"}}) end},
        {text="阅读与下载状态",mandatory=({reading="阅读中",read="全部已读",unread="有未读",downloaded="已下载"})[options.status] or "全部",callback=function() choose("显示哪些漫画","status",{
            {"all","全部"},{"unread","有未读章节"},{"reading","阅读中"},{"read","全部已读"},{"downloaded","有完整离线下载"}}) end},
        {text="清除搜索与筛选",callback=function() app.config.shelf_filter={};apply() end},
    })
end

return S
