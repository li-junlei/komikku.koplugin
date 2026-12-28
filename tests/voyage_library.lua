-- Run on Voyage with a disposable test directory. No changes to user settings.
require("setupkoenv")
local root=assert(arg[1])
assert(root:match("^/tmp/km%-library%-%w+$"))
package.path=root.."/?.lua;plugins/komikku.koplugin/?.lua;"..package.path
local cfg=dofile("settings/komikku.lua")
local socket=require("socket")
local now=socket.gettime
local queue,locks,saves={},0,0
local ui={
    scheduleIn=function(_,dt,fn) queue[fn]=now()+dt end,
    preventStandby=function() locks=locks+1 end,
    allowStandby=function() locks=locks-1 end,
}
local function drain()
    local endtime=now()+100
    while next(queue) do
        assert(now()<endtime)
        local f,t=next(queue)
        for key,due in pairs(queue) do if due<t then f,t=key,due end end
        socket.sleep(math.max(0,t-now()))
        queue[f]=nil
        f()
    end
    assert(locks==0)
end
package.loaded.device={model="KindleVoyage"}
package.loaded["ui/uimanager"]=ui
package.loaded["ui/network/manager"]={isConnected=function() return true end,runWhenConnected=function(_,f)f()end}
package.loaded["ui/trapper"]={wrap=function(_,f)f()end}
cfg.library_view="covers"
cfg.library_filters=cfg.library_filters or {}
cfg.library_filters.sort="random"
package.loaded.km_app={config=cfg,root=root,saveConfig=function()saves=saves+1 end}
local K=require("km_komga")
local request=K.json
local foreground=0
function K.json(...)
    local f=assert(io.open(root.."/requests","a"))
    f:write("1\n");f:close()
    return request(...)
end
local L=require("km_library")
local owner={}
function owner:coverShelf(items,_,_,_,context)
    self.items,self.ctx=items,context
end
local t=now()
L.open(owner,function(fn)foreground=foreground+1;return fn() end)
print("FIRST",owner.ctx.pages,"seconds",now()-t,"MiB",require("km_image").memory())
local function covers(items)
    local list={}
    for _,m in ipairs(items) do
        list[#list+1]={manga=m,path=root.."/"..require("ffi/sha2").md5(m.url)..".jpg"}
    end
    return list
end
local function verify(list)
    for _,v in ipairs(list) do assert((require("libs/libkoreader-lfs").attributes(v.path,"size") or 0)>0) end
end
local worker=require("km_covers")
local first=covers(owner.items)
local nextpage=covers(owner.ctx.ahead)
local grid={}
t=now()
worker.load(grid,first,cfg,function()verify(first) end,true)
drain()
print("COLD_COVERS",#first,now()-t)
t=now()
worker.load(grid,nextpage,cfg,nil,true)
drain()
print("AHEAD",#nextpage,now()-t)
grid.closed=true
local titles,seen={},{}
local elapsed=0
for n=1,math.min(16,owner.ctx.pages) do
    t=now()
    if n>1 then owner.ctx.on_page(n) end
    assert(owner.ctx.page==n)
    if n==2 then verify(covers(owner.items)) end
    elapsed=elapsed+now()-t
    titles[n]=owner.items[1].id
    for _,m in ipairs(owner.items) do assert(not seen[m.id]);seen[m.id]=true end
    drain()
end
for n=#titles,1,-1 do owner.ctx.on_page(n);assert(owner.items[1].id==titles[n]) end
local requests=0
for _ in io.lines(root.."/requests") do requests=requests+1 end
print("PAGES",#titles,"foreground",foreground,"all_requests",requests,"saves",saves,"cached_ms",elapsed*1000)
assert(saves==1 and foreground==1)
print("LIBRARY_PASS")
