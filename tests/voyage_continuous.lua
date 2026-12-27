-- Run from KOReader on Voyage with an isolated directory and one cached image.
io.stdout:setvbuf("no")
require("setupkoenv")
local root,source=arg[1],arg[2]
package.path=root.."/komikku.koplugin/?.lua;"..package.path
local socket=require("socket")
local queue,locks={},0
local timer={
    scheduleIn=function(_,dt,f) queue[f]=socket.gettime()+dt end,
    unschedule=function(_,f) queue[f]=nil end,
    preventStandby=function() locks=locks+1 end,
    allowStandby=function() locks=locks-1 end,
}
local function drain()
    local endtime=socket.gettime()+30
    while next(queue) do
        assert(socket.gettime()<endtime,"timeout")
        local f,t=next(queue)
        for key,due in pairs(queue) do if due<t then f,t=key,due end end
        socket.sleep(math.max(0,t-socket.gettime()))
        queue[f]=nil
        f()
    end
    assert(locks==0)
end
package.loaded["ui/uimanager"]=timer
package.loaded["ui/network/manager"]={isConnected=function()return true end}
package.loaded.device={model="KindleVoyage",screen={getWidth=function()return 1072 end,getHeight=function()return 1448 end}}
package.loaded["document/canvascontext"]={}
package.loaded["document/doccache"]=require("cache"):new{size=12582912,avg_itemsize=500000,enable_eviction_cb=true}
package.loaded["document/pdfdocument"]=require("document/document"):extend{
    dc_null=require("ffi/drawcontext").new()}
package.loaded["document/koptinterface"]={setDefaultConfigurable=function()end}
local app={config={},init=function()end}
package.loaded.km_app=app
local F=require("km_files")
local K=require("km_komga")
local image=assert(F.read(source))
local Image=require("km_image")
local mem=assert(Image.memory())
print("available MiB",mem,"bytes",#image)
assert(mem>=90 and #image<3000000)
Image.validate(source,1)
local c=require("km_cache").new(root.."/cache",app.config)
app.cache=c
local nextchapter={url="test"..socket.gettime(),key="b",name="Chapter B"}
local dir=c:directory(nextchapter.url)
local path=dir.."/chapter.kmk"
K.pages=function() return {{number=1}} end
K.downloadPage=function(_,_,_,dest) F.write(dest,image) end
local doc={is_open=true,km_manifest={pages={1,2,3}},configurable={},render_mode=0}
local ui={document=doc,view={state={page=1,rotation=0,gamma=1,saturation=1}},zooming={}}
function ui.zooming:getZoom(n)
    local r=ui.document:getNativePageDimensions(n)
    return math.min(1072/r.w,1448/r.h)
end
local owner={document=doc,ui=ui,manga={title="Test",key="m"},chapter={},adjacent=function()return nextchapter end}
local M=require("km_continuous")
M.plan(owner,1);drain()
assert(F.read(path) and not c:hasPage(dir,1))
ui.view.state.page=2
M.plan(owner,2);drain()
assert(c:hasPage(dir,1))
print("MANIFEST AND FIRST PAGE PASS")
local m=c:manifest(nextchapter.url)
K.downloadPage=function(_,_,_,dest) F.write(dest,"broken") end
assert(c:startPages(m,dir,{1},true));drain()
assert(c:pageError(dir,1) and F.read(c:pagePath(dir,1))==image)
F.write(c:pagePath(dir,1),"broken")
K.downloadPage=function(_,_,_,dest) F.write(dest,image) end
assert(c:startPages(m,dir,{1},true));drain()
assert(not c:pageError(dir,1) and F.read(c:pagePath(dir,1))==image)
print("BAD REPLACEMENT REJECTED AND SINGLE PAGE RESTORED")
ui.view.state.page=3
M.plan(owner,3);drain()
if mem<200 and not doc.km_cross then
    print("LOW MEMORY SKIP PASS, simulating 210 MiB for small test page")
    Image.memory=function() return 210 end
    M.plan(owner,3);drain()
end
assert(doc.km_cross and not doc.km_cross.pid,"no preview")
local A=require("km_ahead")
A.handoff(doc,path)
M.stop(owner)
local d=require("km_document"):new{file=path}
ui.document=d
local zoom=ui.zooming:getZoom(1)
local open=d._document.openPage
d._document.openPage=function() error("cross chapter cache miss") end
local cached=d:renderPage(1,nil,zoom,0,1,1)
d._document.openPage=open
d.mod_time="cold"
local cold=d:renderPage(1,nil,zoom,0,1,1)
local BB=require("ffi/blitbuffer")
assert(BB.tostring(cached.bb)==BB.tostring(cold.bb))
print("CROSS CHAPTER CACHE HIT AND PIXELS MATCH")
