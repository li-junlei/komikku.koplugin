local WidgetContainer = require("ui/widget/container/widgetcontainer")
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local Menu = require("ui/widget/menu")
local Trapper = require("ui/trapper")
local NetworkMgr = require("ui/network/manager")
local App = require("km_app")
local Sync = require("km_sync")
local Http = require("km_http")
local F = require("km_files")
local Plugin = WidgetContainer:extend{ name = "komikku", is_doc_only = false }

local function message(text) UIManager:show(InfoMessage:new{ text = text }) end
local function hasSync() return App.config.webdav_url and App.config.webdav_url ~= "" end

local function errorText(err)
    -- Do not show remote response bodies, URLs containing credentials, or request headers.
    return tostring(err):gsub("^.-:%d+: ", "")
end

local function worker(task, text)
    local completed, result = Trapper:dismissableRunInSubprocess(function()
        local ok, value = pcall(task)
        return { ok = ok, value = ok and value or errorText(value) }
    end, text or "正在连接…（点击可取消）")
    if not completed then return nil end
    if not result or not result.ok then
        message(result and result.value or "操作未完成，本地进度已保留")
        return nil, result and result.value or "操作未完成，本地进度已保留"
    end
    return result.value
end

function Plugin:init()
    App:init()
    local registry = require("document/documentregistry")
    if not registry.known_providers.komikku then require("km_document"):register(registry) end
    if self.ui and self.ui.menu then self.ui.menu:registerToMainMenu(self) end
    if self.document and self.document.is_komikku then
        -- DocSettingsLoad can be consumed by docsettingtweak before reaching this plugin.
        self.ui:registerPostInitCallback(function()
            require("km_statistics").exclude(self.ui, self.document)
        end)
        require("km_navigation").install(self.ui, self.document, self)
        local m = self.document.km_manifest
        self.manga, self.chapter = App:find(m.manga_key, m.chapter_key)
        self.document.km_failure=function(number)
            UIManager:nextTick(function()
                if self.chapter and self.document.is_open and self.ui:getCurrentPage()==number
                    and self.document.km_bad_page==number then require("km_pageload").start(self) end
            end)
        end
    end
end

function Plugin:addToMainMenu(items)
    local list = {}
    local function add(text, callback)
        list[#list+1] = { text=text, callback=callback }
    end
    if self.document and self.document.is_komikku then
        add("当前漫画", function() self:currentComic() end)
        add("阅读设置", function() require("km_reading").show(self) end)
    else
        list[1] = { text_func=function() return self:resumeText() end, callback=function() self:resume() end }
    end
    add("我的书架", function() self:openShelf() end)
    add("在线书库", function() require("km_library").open(self, worker) end)
    add("下载与缓存", function() require("km_storage").show(self) end)
    add("同步与进度", function() self:status() end)
    add("设置", function() self:settings() end)
    items.komikku = { text="Komikku 漫画", sub_item_table=list }
end

function Plugin:currentComic()
    local doc = self.document
    if not doc or not doc.is_open or not doc.is_komikku then return end
    local manifest = doc.km_manifest
    local m,c = App:find(manifest.manga_key, manifest.chapter_key)
    if not m or not c then message("找不到当前章节，请重新打开漫画。"); return end
    self.manga,self.chapter = m,c
    local list,index = self:orderedChapters(m)
    for i,item in ipairs(list) do if item.key==c.key then index=i; break end end
    local offline = manifest.pages and App.cache:isOffline(doc.km_dir,#manifest.pages)
    self:menu("当前漫画", {
        {text="章节目录", callback=function() self:chapters(m) end},
        {text="上一章", select_enabled=(index or 1)>1, callback=function() self:nextChapter(-1) end},
        {text="下一章", select_enabled=index~=nil and index<#list, callback=function() self:nextChapter(1) end},
        {text=offline and "当前章节已下载" or "下载当前章节", select_enabled=not offline,
            callback=function() if not offline then self:download(m,c) end end},
        {text=m.favorite and "管理收藏" or "加入书架", callback=function()
            if self.document~=doc or not doc.is_open then return end
            local current=App:find(manifest.manga_key)
            if current then require("km_library").manage(self,current,worker) end
        end},
    })
end

-- Only Komikku's list menus use this layout. The reader's top menu is untouched.
local function layoutMenuRows(menu)
    local Font = require("ui/font")
    local Size = require("ui/size")
    local Text = require("ui/widget/textwidget")
    local screen = require("device").screen
    local face = Font:getFace("smallinfofont", menu.font_size)
    local info = Font:getFace("infont", menu.items_mandatory_font_size)
    local sample = require("ui/widget/textboxwidget"):new{ text="A", face=face }
    local line = sample:getSize().h
    sample:free(true)
    -- Match the measured 91 px row pitch of the Voyage entry menu.
    local minimum = Size.item.height_large + 1
    local width = menu.inner_dimen.w - 2 * Size.padding.fullscreen
    local page, used = {}, 0
    menu.page_items = {page}
    for i,item in ipairs(menu.item_table) do
        local available = width
        if item.mandatory then
            -- Measure Chinese values in pixels, not UTF-8 bytes.
            local value = Text:new{ text=tostring(item.mandatory), face=info, bold=item.bold }
            available = available - value:getWidth() - Size.span.horizontal_default
            value:free()
        end
        local label = Text:new{ text=item.text, face=face, bold=item.bold }
        local lines = label:getWidth() * 1.08 > available and 2 or 1
        label:free()
        item.height = math.min(menu.available_height, minimum + (lines - 1) * line)
        if used > 0 and used + item.height > menu.available_height then
            page, used = {}, 0
            menu.page_items[#menu.page_items+1] = page
        end
        page[#page+1] = i
        used = used + item.height
    end
end

function Plugin:menu(title, items)
    for _,item in ipairs(items) do
        if item.select_enabled==false and item.callback then item.dim=true end
    end
    local menu
    menu = Menu:new{
        title = title, item_table = items, is_enable_shortcut = false,
        width = require("device").screen:getWidth(), items_max_lines = 2,
        items_font_size = 19, items_mandatory_font_size = 19,
        is_borderless = true, items_per_page = 14, setupItemHeights = layoutMenuRows,
        close_callback = function() UIManager:close(menu) end,
    }
    function menu:onMenuHold(item)
        if item.hold_callback then item.hold_callback() end
        return true
    end
    local on_close = menu.onCloseWidget
    function menu:onCloseWidget(...)
        if self.closed then return end
        self.closed = true
        for i, value in ipairs(App.menus or {}) do
            if value == self then table.remove(App.menus, i); break end
        end
        if on_close then return on_close(self, ...) end
    end
    App.menus = App.menus or {}
    App.menus[#App.menus + 1] = menu
    UIManager:show(menu)
    return menu
end

function Plugin:closeMenus()
    local menus = App.menus or {}
    App.menus = {}
    for _, menu in ipairs(menus) do UIManager:close(menu) end
end

function Plugin:sync(after, automatic)
    if App.syncing then return end
    if not App.config.webdav_url or App.config.webdav_url == "" then
        message("请先在设置中填写 WebDAV，同步目录与手机保持一致")
        return
    end
    local function run()
        if App.syncing then return end
        App.syncing = true
        Trapper:wrap(function()
            local ok, result = pcall(App.sync, App, function(task)
                if automatic then return require("km_background").run(task, App.root) end
                return worker(task, "正在同步书架与进度…（点击可取消）")
            end)
            App.syncing = false
            if not ok or not result then
                App.state.sync_error = ok and "同步已取消，设备数据已保留" or errorText(result)
                if not automatic and not ok then message(App.state.sync_error) end
            else App.state.sync_error = nil end
            local saved, err = pcall(App.saveState, App)
            if not saved and not automatic then message(errorText(err)) end
            if after then after()
            elseif ok and result and not automatic then self:status()
            elseif ok and result and self.shelf_menu and not self.shelf_menu.closed
                and UIManager.getTopmostVisibleWidget and UIManager:getTopmostVisibleWidget() == self.shelf_menu then
                local context = self.shelf_context or {}
                self:shelf(context.category,context.page,true)
            end
        end)
    end
    if automatic then if NetworkMgr:isConnected() then run() end
    else NetworkMgr:runWhenConnected(run) end
end

function Plugin:openShelf()
    self:shelf()
    if App.config.auto_sync ~= false and NetworkMgr:isConnected() and hasSync() then
        UIManager:nextTick(function() self:sync(nil, true) end)
    end
end

function Plugin:shelf(category, page, cached_only, downloads)
    self.shelf_context = {category=category,page=page}
    local shelf = App:reloadShelf()
    if App.shelf_error then message(App.shelf_error) end
    if not shelf then message("书架为空。请配置 Komga 后浏览书库，将漫画加入书架。") return end
    local filter = App.config.shelf_filter or {}
    if filter.status == "downloaded" and not downloads then
        App.cache:runBatched(function(step)
            local available = {}
            for _, entry in ipairs(App.cache:entries(true,step)) do
                local count = entry.manifest and entry.manifest.pages and #entry.manifest.pages or 0
                if entry.offline and count > 0 and entry.done == count then available[entry.dir] = true end
            end
            return available
        end,function(ok,value)
            if ok then self:shelf(category,page,cached_only,value) else message(errorText(value)) end
        end)
        return
    end
    if self.shelf_menu and not self.shelf_menu.closed then UIManager:close(self.shelf_menu) end
    self.shelf_menu = nil
    local candidates, heading = {}, "我的书架"
    if category == -1 then heading = "未分类" end
    for _,group in ipairs(shelf.categories or {}) do
        if category ~= nil and group.order == category then heading = group.name end
    end
    for _,m in ipairs(shelf.mangas) do
        if m.favorite then
            local visible = category == nil or (category == -1 and #m.categories == 0)
            if not visible then
                for _,id in ipairs(m.categories) do if id == category then visible=true; break end end
            end
            if visible then candidates[#candidates+1]=m end
        end
    end
    local filters = require("km_shelf_filter")
    local mangas, counts = filters.select(App,candidates,filter,downloads)
    local filtered = (filter.search or "") ~= "" or (filter.status and filter.status ~= "all")
    heading = heading .. " · " .. #mangas .. " 本" .. (filtered and " · 已筛选" or "")
    if App.config.shelf_view == "covers" and #mangas > 0 then
        self:coverShelf(mangas,category,page,cached_only,nil,heading,counts)
        return
    end
    local items = {}
    if category == nil then
        items[#items+1] = {text=self:resumeText(),callback=function() self:resume() end}
    else
        items[#items+1] = {text="返回全部书架",callback=function() self:shelf() end}
    end
    items[#items+1] = {text="书架分类",callback=function() self:categories() end}
    items[#items+1] = {text="搜索、筛选与排序",mandatory=filtered and "已筛选" or nil,
        callback=function() filters.show(self,category) end}
    items[#items+1] = {text="切换为封面视图",callback=function()
        App.config.shelf_view="covers"; App:saveConfig(); self:shelf(category)
    end}
    for _,m in ipairs(mangas) do
        items[#items+1] = {text=m.title,mandatory=#m.chapters==0 and "待刷新" or
            (counts[m.key] == #m.chapters and "已读完" or counts[m.key].."/"..#m.chapters.." 章"),
            callback=function() self:chapters(m,require("km_origin").shelf(category,self.shelf_menu and self.shelf_menu.page)) end,
            hold_callback=function() require("km_library").manage(self,m,worker) end}
    end
    if #mangas==0 then
        if filtered then
            items[#items+1]={text="没有匹配结果，清除筛选",callback=function()
                App.config.shelf_filter={};App:saveConfig();self:shelf(category)
            end}
        end
        items[#items+1]={text="去在线书库找漫画",callback=function() require("km_library").open(self,worker) end}
    end
    self.shelf_menu = self:menu(heading, items)
    if page and self.shelf_menu then self.shelf_menu:onGotoPage(math.min(page,self.shelf_menu.page_num)) end
end

function Plugin:coverShelf(mangas, category, page, cached_only, context, heading, counts)
    local Grid = require("km_shelf")
    local selected, current, total = Grid.page(mangas, page)
    if context then selected, current, total = mangas, context.page, context.pages end
    local entries, missing = {}, {}
    local online = not cached_only and NetworkMgr:isConnected()
    local root = App.root .. "/covers"
    require("util").makePath(root)
    local lfs = require("libs/libkoreader-lfs")
    local function coverPath(m)
        return root .. "/" .. require("ffi/sha2").md5((App.config.komga_url or "") .. "\0"
            .. (App.config.komga_user or "") .. "\0" .. (m.url:match("(/api/v1/.*)$") or m.url)) .. ".jpg"
    end
    for _, m in ipairs(selected) do
        local path = coverPath(m)
        local exists = (lfs.attributes(path, "size") or 0) > 0
        if not exists then missing[#missing + 1] = { manga = m, path = path } end
        local read = counts and counts[m.key] or 0
        entries[#entries + 1] = { manga = m, file = exists and path or nil, loading = online and not exists,
            fraction = not context and #m.chapters>0 and read/#m.chapters or nil,
            status = context and "查看章节与收藏" or (#m.chapters == 0 and "待刷新" or (read == #m.chapters and "已读完" or "已读 "..read.." / "..#m.chapters.." 章")) }
    end
    local grid
    local function close() if grid and not grid.closed then UIManager:close(grid) end end
    local header_buttons
    if context then
        header_buttons = {}
        for _, button in ipairs(context.buttons) do
            local callback = button.callback
            header_buttons[#header_buttons + 1] = { text = button.text, callback = function() close(); callback() end }
        end
        header_buttons[#header_buttons + 1] = { text = "关闭", callback = close }
    end
    grid = Grid:new{
        entries = entries, page_number = current, page_count = total,
        title_text = context and context.title or heading, header_buttons = header_buttons,
        on_page = function(number) close(); if context then context.on_page(number) else self:shelf(category, number) end end,
        on_list = function()
            close()
            if context then context.on_list() else App.config.shelf_view = "list"; App:saveConfig(); self:shelf(category) end
        end,
        on_search = function() close(); require("km_shelf_filter").show(self,category) end,
        on_categories = function() close(); self:categories() end,
        on_resume = function() close(); self:resume() end,
        on_select = function(m) close(); if context then context.on_select(m) else self:chapters(m,require("km_origin").shelf(category,current)) end end,
        on_closed = function()
            for i, menu in ipairs(App.menus or {}) do if menu == grid then table.remove(App.menus, i); break end end
        end,
    }
    App.menus = App.menus or {}
    App.menus[#App.menus + 1] = grid
    if not context then self.shelf_menu = grid end
    UIManager:show(grid)
    if online and #missing > 0 then
        require("km_covers").load(grid,missing,App.config,function()
            if grid.closed or (UIManager.getTopmostVisibleWidget and UIManager:getTopmostVisibleWidget() ~= grid) then return end
            close()
            if context then context.reload() else self:shelf(category,current,true) end
        end,context~=nil)
    elseif context and context.ahead and #context.ahead>0 and NetworkMgr:isConnected()
        and (require("km_image").memory() or 0)>=96 then
        local ahead={}
        for _,m in ipairs(context.ahead) do
            local path=coverPath(m)
            if (lfs.attributes(path,"size") or 0)==0 then ahead[#ahead+1]={manga=m,path=path} end
        end
        if #ahead>0 then require("km_covers").load(grid,ahead,App.config,nil,true) end
    end
end

function Plugin:categories()
    local items = { {text="全部书架",callback=function() self:shelf() end}, { text = "未分类", callback = function() self:shelf(-1) end } }
    for _, c in ipairs(App.shelf.categories) do
        items[#items + 1] = { text = c.name, callback = function() self:shelf(c.order) end }
    end
    items[#items+1] = {text="新建分类",callback=function()
        require("km_library").newCategory(self,function(order)
            self:shelf(order); require("km_library").autoSync(self)
        end)
    end}
    self:menu("书架分类", items)
end

function Plugin:orderedChapters(m)
    local chapters = {}
    for _, c in ipairs(m.chapters) do chapters[#chapters + 1] = c end
    table.sort(chapters, function(a, b)
        if a.order == b.order then return a.url < b.url end
        return a.order > b.order
    end)
    return chapters
end

function Plugin:chapters(m,origin)
    local items, first, active, recent = {}, nil, nil, -1
    local chapters = self:orderedChapters(m)
    local rows = {}
    for _,c in ipairs(chapters) do
        local p = App:current(m,c)
        if not p.read then
            first = first or c
            local pos = (App.state.positions or {})[Sync.progressKey(m,c)]
            if (pos or p.page > 0) and (pos and pos.time or 0) > recent then
                active, recent = c, pos and pos.time or 0
            end
        end
        rows[#rows+1] = {text=c.name, mandatory=p.read and "已读" or (p.page>0 and "第 "..(p.page+1).." 页" or nil),
            callback=function() self:openChapter(m,c,nil,origin) end,
            hold_callback=function() self:chapterActions(m,c,origin) end}
    end
    local next_chapter = active or first
    if next_chapter then
        items[#items+1]={text=(active and "继续阅读 · " or "首个未读 · ")..next_chapter.name,
            callback=function() self:openChapter(m,next_chapter,nil,origin) end}
    end
    items[#items+1]={text=#chapters==0 and "暂无章节，点此刷新" or "刷新章节",
        callback=function() require("km_library").refresh(self,m,worker,origin) end}
    items[#items+1]={text=m.favorite and "管理书架收藏" or "加入书架",
        callback=function() require("km_library").manage(self,m,worker) end}
    if #rows>0 then items[#items+1]={text="轻点阅读 · 长按下载或管理缓存",select_enabled=false} end
    for _,row in ipairs(rows) do items[#items+1]=row end
    self:menu(m.title,items)
end

function Plugin:chapterActions(m, c,origin)
    self:menu(c.name, {
        { text = "阅读 / 继续阅读", callback = function() self:openChapter(m, c,nil,origin) end },
        { text = "下载整章（离线阅读）", callback = function() self:download(m, c) end },
        { text = "删除本章下载与图片缓存", callback = function() self:deleteChapter(c) end },
    })
end

function Plugin:prepareChapter(m, c, metadata_only)
    local manifest, dir = App.cache:manifest(c.url)
    manifest.title, manifest.manga_key, manifest.chapter_key = m.title .. " · " .. c.name, m.key, c.key
    F.write(dir .. "/chapter.kmk", require("json").encode(manifest))
    local page = math.max(1, math.min(App:current(m, c).page + 1, #manifest.pages))
    if not metadata_only then App.cache:ensure(manifest, dir, page) end
    return { manifest = manifest, dir = dir, page = page }
end

function Plugin:openChapter(m, c, edge,origin)
    local ready
    local function run()
        Trapper:wrap(function()
            if edge and (not self.chapter or not self.document.is_open) then return end
            if edge then require("km_ahead").handoff(self.document,App.cache:directory(c.url).."/chapter.kmk") end
            require("km_continuous").stop(self)
            App.cache:stopPrefetch()
            App.cache.opening_dir = App.cache:directory(c.url)
            local result = ready or worker(function() return self:prepareChapter(m, c, true) end,
                "正在准备漫画…（点击可取消）")
            if not result then App.cache.opening_dir=nil;return end
            if edge then result.page=edge==1 and 1 or #result.manifest.pages end
            local path = result.dir .. "/chapter.kmk"
            local settings = require("docsettings"):open(path)
            settings:saveSetting("last_page", result.page)
            settings:saveSetting("provider", "komikku")
            settings:flush()
            App.cache:markRead(result.dir)
            App.cache:requestEviction(result.dir)
            if origin then App.pending_browser={path=path,origin=origin} end
            self:closeMenus()
            if edge then
                self.ui:switchDocument(path,true,nil,require("km_document"))
            else
                require("apps/reader/readerui"):showReader(path, require("km_document"))
            end
            App.cache.opening_dir=nil
        end)
    end
    local dir = App.cache:directory(c.url)
    local cached = F.read(dir .. "/chapter.kmk")
    if cached then
        local ok,manifest = pcall(require("json").decode,cached)
        if not ok or type(manifest)~="table" or type(manifest.pages)~="table" or #manifest.pages==0
            or type(manifest.address)~="string" or App.cache:directory(manifest.address)~=dir then
            message("章节缓存损坏，请长按章节删除本章缓存后重新打开。")
            return
        end
        local page = math.max(1, math.min(App:current(m, c).page + 1, #manifest.pages))
        if manifest.manga_key==m.key and manifest.chapter_key==c.key and manifest.title==m.title.." · "..c.name then
            ready={dir=dir,page=page,manifest=manifest}
        end
        if edge then page=edge==1 and 1 or #manifest.pages end
        if App.cache:hasPage(dir, page) then run(); return end
    end
    NetworkMgr:runWhenConnected(run)
end

function Plugin:download(m, c)
    NetworkMgr:runWhenConnected(function()
        Trapper:wrap(function()
            App.cache:stopPrefetch()
            App.cache.download_dir=App.cache:directory(c.url)
            local chapter = worker(function() return self:prepareChapter(m, c, true) end,
                "正在获取章节信息…（点击可取消）")
            if not chapter then App.cache.download_dir=nil;return end
            self:downloadWithProgress(chapter.manifest, chapter.dir)
        end)
    end)
end

function Plugin:downloadWithProgress(manifest, dir)
    App.cache.download_dir=dir
    local ProgressDialog = require("ui/widget/progressbardialog")
    local dialog = ProgressDialog:new{
        title = "正在下载整章", subtitle = "准备下载…",
        progress_max = #manifest.pages, refresh_time_seconds = 1,
    }
    -- shortcut: subtitle layout follows KOReader 2026.07.2; recheck if its dialog layout changes.
    local group = dialog[1][1]
    local label = group[2]
    local closed, last_text = false, nil
    function dialog:onCloseWidget()
        closed = true
        return ProgressDialog.onCloseWidget(self)
    end
    local poll, cursor = nil, {}
    poll = function()
        if closed then return end
        local done, total, current, bytes = App.cache:downloadProgress(manifest, dir, cursor)
        local percent = math.floor(done * 100 / total)
        local text = string.format("%d / %d 页（%d%%）", done, total, percent)
        if current then text = text .. string.format(" · 第 %d 页：%.0f KiB", current, bytes / 1024) end
        text = text .. " · 点击取消"
        if text ~= last_text then
            last_text = text
            label:setText(text)
            group:resetLayout()
            dialog.progress_bar:setPercentage(done / total)
            UIManager:setDirty(dialog, "ui")
        end
        UIManager:scheduleIn(1, poll)
    end
    dialog:show()
    poll()
    local ok, result = pcall(worker, function()
        App.cache:download(manifest, dir)
        return true
    end, dialog)
    UIManager:unschedule(poll)
    App.cache.download_dir=nil
    -- Trapper's callback resumes its coroutine: never invoke it again on normal completion.
    dialog.dismiss_callback = nil
    if not closed then dialog:close() end
    if not ok then message(errorText(result))
    elseif result then message("整章已下载，可离线阅读。") end
end

function Plugin:deleteChapter(c)
    local dir = App.cache:directory(c.url)
    local reader = require("apps/reader/readerui").instance
    if reader and reader.document and reader.document.is_open and reader.document.file == dir .. "/chapter.kmk" then
        message("请先关闭当前章节，再删除下载。") return
    end
    local confirm
    confirm = require("ui/widget/confirmbox"):new{
        text = "删除“" .. c.name .. "”的本地下载？阅读进度会保留。",
        ok_callback = function()
            App.cache:runBatched(function(step) App.cache:removeDir(dir,step,true) end,function(ok,err)
                message(ok and "下载已删除，阅读进度已保留。" or errorText(err))
            end)
        end,
    }
    UIManager:show(confirm)
end

function Plugin:resume()
    local last = App.state.last
    if last then
        local m, c = App:find(last.manga, last.chapter)
        if c then self:openChapter(m, c); return end
    end
    message("暂无可继续阅读的记录，请从书架选择漫画。")
end

function Plugin:resumeText()
    local last = App.state.last
    local manga = last and App:find(last.manga)
    return manga and ("继续阅读 — " .. manga.title) or "继续阅读"
end

function Plugin:refreshReadingIdentity()
    if self.manga and self.manga.key and self.chapter then
        local m,c = App:find(self.manga.key,self.chapter.key)
        if c then self.manga,self.chapter = m,c end
    end
end

function Plugin:adjacent(direction)
    self:refreshReadingIdentity()
    if not self.chapter then return end
    local list = self:orderedChapters(self.manga)
    for i, c in ipairs(list) do
        if c.key == self.chapter.key then
            return list[i + (direction or 1)]
        end
    end
end

function Plugin:nextChapter(direction,continuous)
    local target=self:adjacent(direction)
    if target then self:openChapter(self.manga,target,continuous and direction)
    else message(direction == -1 and "已经是第一章。" or "已经是最后一章。") end
end

function Plugin:turnChapter(direction)
    if App.config.comic_continuous==false or not self:adjacent(direction) then return false end
    if self.turn_pending then return true end
    self.turn_pending=true
    local page=self.ui:getCurrentPage()
    UIManager:nextTick(function()
        self.turn_pending=nil
        if self.chapter and self.document.is_open and self.ui:getCurrentPage()==page then
            self:nextChapter(direction,true)
        end
    end)
    return true
end

function Plugin:currentBook()
    self:refreshReadingIdentity()
    local m=self.manga
    if not m then return end
    local O=require("km_origin")
    local o=O.read(m)
    local label="返回我的书架"
    if o and o.kind=="library" then label="返回在线书库"
    elseif o and o.kind=="storage" then label=o.offline and "返回离线下载" or "返回阅读缓存" end
    self:menu(m.title,{
        {text="阅读 / 章节列表",callback=function() self:chapters(m) end},
        {text=m.favorite and "管理收藏" or "加入书架",callback=function()
            require("km_library").manage(self,m,worker)
        end},
        {text="简介",callback=function()
            local intro=require("km_proto").get(m.fields or {},6,"",2)
            message(intro~="" and intro or "暂无简介")
        end},
        {text="返回阅读",callback=function() self:closeMenus() end},
        {text=label,callback=function()
            self:closeMenus()
            require("km_navigation").home(self.ui,function()
                local fm=require("apps/filemanager/filemanager").instance
                local owner=Plugin:extend{ui=fm}
                if not pcall(O.restore,owner,o,worker) then owner:shelf() end
            end)
        end},
    })
end

function Plugin:readerContents()
    self:refreshReadingIdentity()
    if not self.chapter then return end
    local list, index = self:orderedChapters(self.manga)
    for i, c in ipairs(list) do if c.key == self.chapter.key then index = i; break end end
    local function run(fn) return function() self:closeMenus(); fn() end end
    local items = {
        { text = "当前书籍", callback = run(function() self:currentBook() end) },
        { text = "上一章", select_enabled = index and index > 1 or false,
            callback = run(function() self:nextChapter(-1) end) },
        { text = "本页修复与重试", callback = run(function() require("km_pageload").options(self) end) },
        { text = "下一章", select_enabled = index and index < #list or false,
            callback = run(function() self:nextChapter(1) end) },
    }
    local current = self.ui:getCurrentPage()
    for page = 1, self.document:getPageCount() do
        items[#items + 1] = { text = "第 " .. page .. " 页", mandatory = page == current and "当前页" or nil,
            callback = run(function() self.ui:handleEvent(require("ui/event"):new("GotoPage", page)) end) }
    end
    self:menu("漫画目录 · " .. self.chapter.name, items)
end

function Plugin:updateMenu()
    local version = assert(loadfile(self.path .. "/_meta.lua"))().version
    local quality = require("km_quality")
    self:menu("关于与更新 · v" .. version, {
        { text = (require("km_update").voyage() and "Voyage 更新 · " or "通用更新 · ")
            .. (quality.accelerated and quality.canFinish and "原生库已加载" or "未加载原生库"), select_enabled=false },
        { text = "检查更新", callback = function() require("km_update").show(self, worker) end },
        { text = "从本地安装更新", callback = function() require("km_update").chooseLocal(self, worker) end },
        { text = "使用说明", callback = function()
            self:menu("使用说明", {
                {text="连接与同步", callback=function()
                    message("在书库连接中填写 Komga 的 HTTPS 地址和账号。跨设备同步可选，使用 WebDAV 时请与手机保持相同目录和图源。账号信息保存在设备本地，请妥善保管设备及备份。")
                end},
                {text="阅读与下载", callback=function()
                    message("轻点章节开始阅读，长按可下载整章。阅读缓存默认上限为 128 MiB，设为 0 可关闭自动清理。当前章节和离线下载受保护。")
                end},
                {text="画质与性能", callback=function()
                    message("画质优化会调整灰度和缩放，夜间模式暂停增强。预渲染只处理已下载页面，内存不足时自动减量。原图解码会增加大图内存占用。")
                end},
            })
        end },
    })
end

function Plugin:syncSettings()
    self:menu("同步设置", {
        { text="WebDAV 连接", callback=function() self:connectionSettings("webdav") end },
        { text=(App.config.auto_sync==false and "☐ " or "☑ ").."自动同步", callback=function()
            App.config.auto_sync = App.config.auto_sync == false
            App:saveConfig(); self:syncSettings()
        end },
        { text="手机图源匹配", callback=function() require("km_library").sourceSettings(self) end },
    })
end

function Plugin:settings()
    self:menu("Komikku 设置", {
        { text="书库连接", callback=function()
            self:menu("书库连接", {
                {text="Komga 服务器", callback=function() self:connectionSettings("komga") end},
                {text="Komga 局域网", callback=function() require("km_lan").menu(self,worker) end},
                {text="章节命名", callback=function() require("km_library").chapterSettings() end},
                {text="自定义 CA 证书",mandatory="Komga 和 WebDAV",callback=function() self:caSetting() end},
            })
        end },
        { text="阅读设置", callback=function() require("km_reading").show(self) end },
        { text="同步设置", callback=function() self:syncSettings() end },
        { text="数据维护", callback=function() self:maintenance() end },
        { text="关于与更新", callback=function() self:updateMenu() end },
    })
end

function Plugin:maintenance()
    local items = {
        { text="恢复书架备份", callback=function()
            UIManager:show(require("ui/widget/confirmbox"):new{
                text = "恢复上一份有效书架？当前文件会另存保留，阅读进度不变。",
                ok_callback = function()
                    if App.syncing then message("请等待同步完成。"); return end
                    local ok, err = pcall(App.restoreShelf, App)
                    message(ok and "书架已恢复。" or errorText(err))
                end,
            })
        end },
        { text="清理无效浏览资料", callback=function() require("km_storage").prune() end },
    }
    if self.document and self.document.is_komikku and self.document.is_open then return self:menu("数据维护",items) end
    App.cache:runBatched(function(step)
        return require("km_statistics").count(App.cache.root,step)
    end,function(ok,count)
        if ok and count>0 then
            items[#items+1]={text="清理旧阅读统计", mandatory=tostring(count).." 条",
                callback=function() self:cleanReadingRecords() end}
        elseif not ok then
            items[#items+1]={text="无法检查旧阅读统计",select_enabled=false}
        end
        self:menu("数据维护",items)
    end)
end

function Plugin:cleanReadingRecords()
    if self.document and self.document.is_komikku and self.document.is_open then
        message("请先返回文件管理器，再清理旧阅读记录。") return
    end
    UIManager:show(require("ui/widget/confirmbox"):new{
        text = "清理能通过本插件书籍设置确认归属的旧阅读统计？会先备份统计数据库。普通书籍、漫画进度和同步数据保留。",
        ok_callback = function()
            Trapper:wrap(function()
                local result = worker(function()
                    local count, backup = require("km_statistics").clean(App.cache.root, App.root)
                    return { count = count, backup = backup }
                end, "正在备份并清理本插件旧阅读统计…")
                if result then
                    require("km_history").prune()
                    message("已清理 " .. result.count .. " 部可确认归属的章节统计。缓存及书籍设置都已丢失的旧记录需在 KOReader 统计中手动删除。")
                end
            end)
        end,
    })
end

function Plugin:connectionSettings(service)
    local dialog
    local fields = {
        { description = "HTTPS 地址", text = App.config[service .. "_url"] or "", hint = "https://…" },
        { description = "用户名", text = App.config[service .. "_user"] or "" },
        { description = "密码", text = App.config[service .. "_password"] or "", text_type = "password" },
    }
    if service == "webdav" then fields[#fields + 1] = {
        description = "同步目录（与手机一致，可留空）", text = App.config.webdav_folder or "",
    } end
    dialog = require("ui/widget/multiinputdialog"):new{
        title = service == "komga" and "Komga 连接" or "WebDAV 同步",
        fields = fields,
        buttons = { {
            { text = "取消", callback = function() UIManager:close(dialog) end },
            { text = "保存", callback = function()
                if App.syncing then message("正在同步，请完成后再更改连接设置。"); return end
                local values = dialog:getFields()
                local address = values[1]:match("^%s*(.-)%s*$")
                local ok, base = true, ""
                if service ~= "webdav" or address ~= "" then ok, base = pcall(Http.validateBase, address) end
                if not ok then message(errorText(base)); return end
                if values[2]:find(":") then message("用户名不能包含冒号"); return end
                if service == "webdav" and base ~= "" then
                    local valid, err = pcall(Http.webdavUrl, { webdav_url = base, webdav_folder = values[4] })
                    if not valid then message(errorText(err)); return end
                end
                local identity_changed = base ~= App.config[service .. "_url"] or values[2] ~= App.config[service .. "_user"]
                    or (service == "webdav" and values[4] ~= App.config.webdav_folder)
                if identity_changed and self.chapter then
                    message("请先关闭漫画，再更换连接地址、用户或同步目录。") return
                end
                if service == "webdav" and base ~= "" and hasSync()
                        and (next(App.state.pending) or next(App.state.shelf_changes or {})) and (
                    base ~= App.config.webdav_url or values[2] ~= App.config.webdav_user
                    or values[4] ~= App.config.webdav_folder) then
                    message("还有待同步进度。请先同步，再更换 WebDAV 地址、用户或目录。") return
                end
                App.config[service .. "_url"], App.config[service .. "_user"], App.config[service .. "_password"] = base, values[2], values[3]
                if service == "webdav" then App.config.webdav_folder = values[4] end
                if service == "webdav" and identity_changed then App.config.komga_source_id = nil end
                if service=="komga" and identity_changed then
                    App.config.komga_lan_url,App.config.komga_lan_pin,App.config.komga_lan_enabled=nil,nil,nil
                    require("km_lan").reset()
                end
                App:saveConfig()
                if identity_changed and service == "webdav" then
                    App.state.shelf_changes = App.state.shelf_changes or {}
                    App.state.category_changes = App.state.category_changes or {}
                    for _, category in ipairs(App:reloadShelf().categories) do App.state.category_changes[category.name] = true end
                    for _, m in ipairs(App:reloadShelf().mangas) do
                        if m.favorite then App.state.shelf_changes[m.key] = true end
                    end
                    App:saveState()
                end
                UIManager:close(dialog)
                message("设置已保存。")
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Plugin:caSetting()
    local dialog
    dialog = require("ui/widget/inputdialog"):new{
        title = "自定义 CA 证书路径", input = App.config.ca_file or "",
        input_hint = "留空使用 KOReader 的 CA 证书",
        buttons = { {
            { text = "取消", callback = function() UIManager:close(dialog) end },
            { text = "保存", callback = function()
                App.config.ca_file = dialog:getInputText()
                App:saveConfig(); UIManager:close(dialog)
            end },
        } },
    }
    UIManager:show(dialog); dialog:onShowKeyboard()
end

function Plugin:status()
    local items = {}
    local function line(text) items[#items+1] = {text=text,select_enabled=false} end
    local function count(t)
        local n=0
        for _ in pairs(t or {}) do n=n+1 end
        return n
    end
    local state=App.state
    if hasSync() then
        items[#items+1]={text=App.syncing and "正在同步…" or (state.sync_error and "重试同步" or "立即同步"),
            select_enabled=not App.syncing,callback=function() self:sync() end}
        line("上次成功："..(state.last_sync and os.date("%m-%d %H:%M:%S",state.last_sync) or "尚未同步"))
    else
        line("当前使用本地阅读进度")
        items[#items+1]={text="配置跨设备同步",callback=function() self:syncSettings() end}
        return self:menu("同步与进度", items)
    end
    if state.sync_error then line("最近结果："..state.sync_error) end
    if App.shelf_error then line(App.shelf_error) end
    if App.progress_error then line(App.progress_error) end
    if App.cache.maintenance_error then line("缓存清理："..App.cache.maintenance_error) end
    local changes=count(state.shelf_changes)+count(state.category_changes)
    line("待同步：书架 "..changes.." 项 · 阅读进度 "..count(state.pending).." 条")
    if count(state.local_progress)>0 then
        line("本地阅读记录 "..count(state.local_progress).." 条（未收藏，不计入待同步）")
    end
    if next(state.pending or {}) then
        local pending={}
        for k in pairs(state.pending) do pending[k]=true end
        for _,m in ipairs(App:allMangas()) do
            for _,c in ipairs(m.chapters) do
                local k=Sync.progressKey(m,c)
                if pending[k] then
                    line(((state.sync_unmatched or {})[k] and "未匹配：" or "待同步：")..m.title.." · "..c.name)
                    pending[k]=nil
                end
            end
        end
        if next(pending) then line("未找到对应章节："..count(pending).." 条（已保留）") end
    end
    items[#items+1]={text="同步设置",callback=function() self:syncSettings() end}
    self:menu("同步与进度", items)
end

function Plugin:onReaderReady()
    if self.manga and App.pending_browser then
        local pending=App.pending_browser
        App.pending_browser=nil
        if pending.path==self.document.file and not require("km_origin").save(self.manga,pending.origin) then
            message("浏览位置保存失败，返回时将打开我的书架。")
        end
    end
    if self.document and self.document.is_komikku then App.cache.active_dir = self.document.km_dir end
    if self.document and self.document.is_komikku then UIManager:setDirty(self.ui.dialog, "full") end
    if not self.chapter then return end
    local doc = self.document
    if not require("km_pageload").start(self) then return end
    self:planPages(self.ui:getCurrentPage())
end

function Plugin:planPages(page)
    local doc=self.document
    local previous=doc.km_direction or 1
    doc.km_direction=App.cache:prefetch(doc.km_manifest,doc.km_dir,page) or 1
    if doc.km_direction~=previous and self.ui.hinting then self.ui.hinting:onHintPage() end
    if doc.km_manifest.pages then require("km_continuous").plan(self,page) end
end

function Plugin:onPageUpdate(page)
    if self.document and self.document.is_komikku then UIManager:setDirty(self.ui.dialog, "full") end
    if not self.chapter then return end
    UIManager:nextTick(function()
        if not self.chapter or not self.document or not self.document.is_open then return end
        local doc = self.document
        if self.ui:getCurrentPage() ~= page then return end
        if not require("km_pageload").start(self) then return end
        local ok, err = pcall(App.record, App, self.manga, self.chapter, page, doc:getPageCount(), doc.km_dir)
        if not ok then message(errorText(err)) end
        self:planPages(page)
    end)
end

function Plugin:onSuspend()
    require("km_continuous").stop(self)
    if self.document and self.document.km_ahead then require("km_ahead").stop(self.document) end
    if self.chapter then
        require("km_pageload").stop(self)
        App.cache:stopPrefetch()
        if self.document.km_bad_page~=self.ui:getCurrentPage() then
            local ok, err = pcall(App.record, App, self.manga, self.chapter, self.ui:getCurrentPage(),
                self.document:getPageCount(), self.document.km_dir)
            if not ok then message(errorText(err)) end
        end
        local saved, failure = pcall(App.saveState, App)
        if not saved then message(errorText(failure)) end
    end
end

function Plugin:onCloseDocument()
    if not self.chapter then return end
    self:onSuspend()
    App.cache.active_dir = nil
    self.chapter, self.manga = nil, nil
    UIManager:nextTick(function()
        local ok, err = pcall(App.cache.requestEviction, App.cache)
        if not ok then message(errorText(err)) end
    end)
    if App.config.auto_sync ~= false and hasSync() and NetworkMgr:isConnected() then
        UIManager:nextTick(function() self:sync(nil, true) end)
    end
end

function Plugin:onNetworkConnected()
    if App.config.komga_lan_enabled then require("km_lan").reset() end
    if self.chapter and App.config.auto_sync ~= false and hasSync() then
        UIManager:nextTick(function() self:sync(nil, true) end)
    end
end

function Plugin:onResume()
    if App.config.komga_lan_enabled then require("km_lan").reset() end
    if self.chapter and NetworkMgr:isConnected() then
        self:onNetworkConnected()
        UIManager:nextTick(function()
            if self.chapter and require("km_pageload").start(self) then self:planPages(self.ui:getCurrentPage()) end
        end)
    end
end

return Plugin
