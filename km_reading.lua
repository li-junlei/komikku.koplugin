local App = require("km_app")
local R = {}

-- Keep the existing keys so upgrades and rollbacks share identical preferences.
local function depth(c)
    if c.comic_ahead==false then return 0 end
    return c.comic_ahead_two==false and 1 or 2
end

local function apply(owner,kind)
    App:saveConfig()
    local doc=owner.document
    if not doc or not doc.is_komikku or not doc.is_open then return end
    if doc.km_ahead then require("km_ahead").stop(doc) end
    if doc.km_cross then require("km_ahead").discard(doc) end
    if kind=="ahead" then
        if depth(App.config)>0 and owner.ui.hinting then owner.ui.hinting:onHintPage() end
        return
    end
    if kind=="decode" then
        doc.km_sizes=nil
        doc:invalidatePage(owner.ui:getCurrentPage())
    end
    owner.ui:handleEvent(require("ui/event"):new("RedrawCurrentPage"))
    require("ui/uimanager"):setDirty(owner.ui.dialog,"full")
end

local function choice(owner,title,current,values,save,enabled)
    local row={text=title,select_enabled=enabled~=false,dim=enabled==false}
    local options={}
    for _,entry in ipairs(values) do
        local value,label=entry[1],entry[2]
        if value==current then row.mandatory=label end
        options[#options+1]={text=label,mandatory=value==current and "●" or nil,
            callback=function() if current~=value then save(value) end end}
    end
    row.callback=function() owner:menu(title,options) end
    return row
end

function R.quality(owner)
    local c=App.config
    local enabled=c.comic_quality~=false
    local q=require("km_quality")
    local function set(key)
        return function(value) c[key]=value;apply(owner,"quality") end
    end
    local function toggle(label,key,active)
        local checked=c[key]~=false
        return {text=(checked and "☑ " or "☐ ")..label,select_enabled=active,dim=not active,
            callback=function() set(key)(not checked) end}
    end
    local gamma={}
    for _,v in ipairs({.9,1,1.05,1.12,1.25}) do
        gamma[#gamma+1]={v,string.format("%.2f",v)}
    end
    local dither=choice(owner,"灰阶抖动",c.comic_dither or "fs",
        {{"off","关闭"},{"bayer","有序抖动"},{"fs","误差扩散"}},
        set("comic_dither"),enabled and q.canFinish)
    -- Preserve an explicit legacy system preference until the user picks a mode.
    if c.comic_dither=="system" then dither.mandatory="跟随系统（原设置）" end
    owner:menu("漫画画质",{
        toggle("画质优化","comic_quality",true),
        toggle("智能裁白边","comic_trim",enabled and q.accelerated),
        choice(owner,"Gamma 调节",c.comic_gamma or 1,gamma,set("comic_gamma"),enabled),
        choice(owner,"线条锐化",c.comic_sharp or 2,{{0,"关闭"},{2,"轻度"},{4,"标准"}},
            set("comic_sharp"),enabled and q.canFinish),
        dither,
        {text="恢复默认画质",callback=function()
            c.comic_quality,c.comic_trim,c.comic_gamma,c.comic_sharp,c.comic_dither=true,true,1,2,"fs"
            apply(owner,"quality")
        end},
    })
end

function R.performance(owner)
    local c=App.config
    owner:menu("阅读性能",{
        choice(owner,"后台预渲染",depth(c),{{0,"关闭"},{1,"一页"},{2,"两页"}},function(value)
            c.comic_ahead=value>0
            c.comic_ahead_two=value==2
            apply(owner,"ahead")
        end),
        choice(owner,"图片解码",c.comic_original==true,{{false,"标准"},{true,"原图（高内存）"}},function(value)
            c.comic_original=value
            apply(owner,"decode")
        end),
        choice(owner,"整页连续跨章",c.comic_continuous~=false,{{true,"开启"},{false,"关闭"}},function(value)
            c.comic_continuous=value
            App:saveConfig()
            if owner.chapter then
                require("km_continuous").stop(owner)
                if value then owner:planPages(owner.ui:getCurrentPage()) end
            end
        end),
    })
end

function R.show(owner)
    owner:menu("阅读设置",{
        {text="漫画画质",callback=function() R.quality(owner) end},
        {text="阅读性能",callback=function() R.performance(owner) end},
    })
end

return R
