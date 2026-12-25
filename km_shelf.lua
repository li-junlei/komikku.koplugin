local InputContainer = require("ui/widget/container/inputcontainer")
local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local VerticalGroup = require("ui/widget/verticalgroup")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local ButtonTable = require("ui/widget/buttontable")
local Geom = require("ui/geometry")
local Font = require("ui/font")
local UIManager = require("ui/uimanager")
local Device = require("device")
local Grid = InputContainer:extend{ covers_fullscreen = true }
local Tile = InputContainer:extend{}

function Grid.page(mangas, page)
    local total = math.max(1, math.ceil(#mangas / 6))
    page = math.max(1, math.min(page or 1, total))
    local entries = {}
    for i = (page - 1) * 6 + 1, math.min(page * 6, #mangas) do entries[#entries + 1] = mangas[i] end
    return entries, page, total
end

function Tile:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
    local pad = Device.screen:scaleBySize(8)
    local w, h = self.width - 2 * pad - 2, self.height - 2 * pad - 2
    local bb = require("ffi/blitbuffer")
    local gap = Device.screen:scaleBySize(10)
    local image_w = math.min(math.floor(w*0.42),math.floor(h*0.71))
    local image_h = math.min(h,math.floor(image_w*1.45))
    local text_w = w - image_w - gap
    local cover
    if self.entry.file then
        cover = require("ui/widget/imagewidget"):new{
            file=self.entry.file,width=image_w,height=image_h,scale_factor=0,file_do_cache=false,
        }
        if not pcall(cover.getSize,cover) then cover:free();os.remove(self.entry.file);cover=nil end
    end
    local face = Font:getFace("smallinfofont",16)
    if not cover then
        cover = FrameContainer:new{padding=0,bordersize=0,background=bb.COLOR_GRAY_E,
            CenterContainer:new{dimen=Geom:new{w=image_w,h=image_h},
                TextWidget:new{text=self.entry.loading and "加载中…" or "无封面",face=face,max_width=image_w},
            },
        }
    end
    local status = TextWidget:new{text=self.entry.status,face=face,max_width=text_w,fgcolor=bb.COLOR_GRAY_4}
    local title_h = math.min(Device.screen:scaleBySize(82), h-status:getSize().h-gap)
    local details = VerticalGroup:new{align="left",
        TextBoxWidget:new{text=self.entry.manga.title,face=Font:getFace("smallinfofontbold",20),
            width=text_w,height=title_h,alignment="left",height_overflow_show_ellipsis=true},
        status,
    }
    if self.entry.fraction then
        local bar = require("ui/widget/container/widgetcontainer"):new{dimen=Geom:new{w=text_w,h=gap}}
        function bar:paintTo(canvas,x,y)
            local thickness = math.max(2,math.floor(gap/4))
            canvas:paintRect(x,y+gap-thickness,text_w,thickness,bb.COLOR_GRAY_D)
            local filled = math.floor(text_w*self.fraction)
            if filled>0 then canvas:paintRect(x,y+gap-thickness,filled,thickness,bb.COLOR_BLACK) end
        end
        bar.fraction=self.entry.fraction
        details[#details+1]=bar
    end
    self[1] = CenterContainer:new{dimen=self.dimen:copy(),
        HorizontalGroup:new{align="center",cover,
            require("ui/widget/container/widgetcontainer"):new{dimen=Geom:new{w=gap,h=1}},details},
    }
    self.ges_events.Select = { require("ui/gesturerange"):new{ ges = "tap", range = self.dimen } }
end

function Tile:onSelect() self.callback(self.entry.manga); return true end

function Grid:init()
    local screen = Device.screen
    self.dimen = screen:getSize()
    local pad = screen:scaleBySize(6)
    local width = self.dimen.w - 2 * pad
    local title = TextWidget:new{
        text = self.title_text or (#self.entries > 0 and "Komikku 缩略图书架" or "此分类暂无漫画"),
        face = Font:getFace("smalltfont"), max_width = width,
    }
    local header = ButtonTable:new{ width = width, buttons = { self.header_buttons or {
        { text = "列表", callback = self.on_list },
        { text = "分类", callback = self.on_categories },
        { text = "搜索筛选", callback = self.on_search },
        { text = "续读", callback = self.on_resume },
        { text = "关闭", callback = function() self:onClose() end },
    } } }
    local footer = ButtonTable:new{ width = width, buttons = { {
        { text = "上一页", enabled = self.page_number > 1, callback = function() self:onPrevPage() end },
        { text = self.page_number .. " / " .. self.page_count, enabled = false },
        { text = "下一页", enabled = self.page_number < self.page_count, callback = function() self:onNextPage() end },
    } } }
    local cell_w = math.floor(width / 2)
    local cell_h = math.floor((self.dimen.h - 2 * pad - title:getSize().h - header:getSize().h - footer:getSize().h) / 3)
    local layout = VerticalGroup:new{ align = "center", title, header }
    for row = 0, 2 do
        local line = HorizontalGroup:new{}
        for col = 1, 2 do
            local entry = self.entries[row * 2 + col]
            line[#line + 1] = entry and Tile:new{
                entry = entry, width = cell_w, height = cell_h, callback = self.on_select,
            } or require("ui/widget/container/widgetcontainer"):new{ dimen = Geom:new{ w = cell_w, h = cell_h } }
        end
        layout[#layout + 1] = line
    end
    layout[#layout + 1] = footer
    self[1] = FrameContainer:new{
        background = require("ffi/blitbuffer").COLOR_WHITE, padding = 0, bordersize = 0,
        CenterContainer:new{ dimen = self.dimen:copy(), layout },
    }
    self.ges_events.Swipe = {require("ui/gesturerange"):new{ges="swipe",range=self.dimen}}
    if Device:hasKeys() then
        self.key_events.NextPage = { { Device.input.group.PgFwd } }
        self.key_events.PrevPage = { { Device.input.group.PgBack } }
        self.key_events.Close = { { Device.input.group.Back } }
    end
end

function Grid:onSwipe(_, gesture)
    if gesture.direction == "west" then return self:onNextPage() end
    if gesture.direction == "east" then return self:onPrevPage() end
    if gesture.direction == "south" then return self:onClose() end
    return true
end

function Grid:onNextPage()
    if self.page_number < self.page_count then self.on_page(self.page_number + 1) end
    return true
end

function Grid:onPrevPage()
    if self.page_number > 1 then self.on_page(self.page_number - 1) end
    return true
end

function Grid:onClose() UIManager:close(self); return true end
function Grid:onShow() UIManager:setDirty(self, "ui"); return true end
function Grid:onCloseWidget()
    self.closed = true
    self:free()
    if self.on_closed then self.on_closed() end
    UIManager:setDirty(nil, "ui")
end

return Grid
