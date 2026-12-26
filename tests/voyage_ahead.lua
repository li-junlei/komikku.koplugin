io.stdout:setvbuf("no")
require("setupkoenv")
package.path="plugins/komikku.koplugin/?.lua;"..package.path
local clock=require("socket").gettime
local queue={}
local timer={scheduleIn=function(_,dt,f) queue[f]=clock()+dt end,unschedule=function(_,f) queue[f]=nil end}
package.loaded["ui/uimanager"]=timer
package.loaded.device={screen={getWidth=function() return 1072 end,getHeight=function()return 1448 end}}
package.loaded["document/canvascontext"]={}
local cache=require("cache"):new{size=12582912,avg_itemsize=500000,enable_eviction_cb=true}
package.loaded["document/doccache"]=cache
local D=require("document/document")
package.loaded["document/pdfdocument"]=D
package.loaded["document/koptinterface"]={setDefaultConfigurable=function()end}
local app={config={},init=function()end,cache={hasPage=function(_,_,n)return arg[n-1]~=nil end,pagePath=function(_,_,n)return arg[n-1]end,directory=function()return "/tmp/kmnext" end}}
package.loaded.km_app=app
local pages={{}}
for i=1,#arg do pages[i+1]={} end
package.loaded.km_files={read=function()return "mock" end}
package.loaded.json={decode=function()return {pages=pages} end}
local doc=require("km_document"):extend{file="/tmp/kmnext/test.kmk",configurable={},info={},bbox={},dc_null=require("ffi/drawcontext").new(),updateColorRendering=function(self)self.render_color=false end,_readMetadata=function()end}
doc:init()
local ui={document=doc,view={state={page=1,rotation=0,gamma=1,saturation=1},hinting=true},zooming={},hinting={}}
function ui.zooming:getZoom(n)
 local r=doc:getNativePageDimensions(n)
 return math.min(1072/r.w,1448/r.h)
end
require('km_navigation').install(ui,doc)
local ffi=require('ffi')
local BB=require('ffi/blitbuffer')
local A=require("km_ahead")
local function pump()
 local f,t=next(queue)
 assert(f,"missing callback")
 require("socket").sleep(math.max(0,t-clock()))
 queue[f]=nil;f()
end
-- Run on Voyage with cached paths as arguments. No settings or network access.
local img=require("km_image")
local memory=img.memory
img.memory=function() return 100 end
ui.hinting:onHintPage()
pump()
assert(not doc.km_ahead and not next(queue))
img.memory=memory
app.config.comic_ahead=false
ui.hinting:onHintPage()
assert(not doc.km_ahead)
app.config.comic_ahead=true
app.config.comic_ahead_two=false
ui.hinting:onHintPage()
local waiting=doc.km_ahead
ui.hinting:onHintPage()
assert(waiting==doc.km_ahead)
A.stop(doc)
assert(not next(queue))
ui.hinting:onHintPage()
pump()
local job=assert(doc.km_ahead)
local tmp=job.tmp
assert(job.pid)
require("socket").sleep(.05)
A.stop(doc)
while next(queue) do pump() end
assert(not doc.km_ahead and not job.mem and not io.open(tmp,"rb"))
print("CANCEL, MEMORY, SWITCH PASS")
if #arg>=3 then
 local function hint()
  ui.hinting:onHintPage()
  return doc.km_ahead
 end
 local function drain()
  while doc.km_ahead do pump() end
 end
 local function hit(n)
  local open=doc._document.openPage
  doc._document.openPage=function() error("cache miss "..n) end
  local tile=doc:renderPage(n,nil,ui.zooming:getZoom(n),0,1,1)
  doc._document.openPage=open
  assert(tile.pageno==n)
 end
 assert(hint().n==2)
 drain()
 hit(2)
 assert(not hint() and not doc.km_sizes[3])
 app.config.comic_ahead_two=true
 img.memory=function() return 180 end
 assert(hint().n==3)
 drain()
 assert(not doc.km_sizes[3])
 img.memory=memory
 doc.mod_time="double"
 assert(hint().n==2)
 while doc.km_ahead and doc.km_ahead.n==2 do pump() end
 hit(2)
 local second=assert(doc.km_ahead)
 assert(second.n==3 and not second.pid and hint()==second)
 drain()
 hit(2);hit(3)
 assert(not hint() and not doc.km_sizes[4])
 ui.view.state.page=2
 assert(hint().n==4)
 pump()
 local running=assert(doc.km_ahead)
 ui.view.state.page=3
 assert(hint()==running)
 drain()
 hit(4)
 assert(not hint())
 doc.mod_time="single"
 doc.km_sizes={}
 app.config.comic_ahead_two=false
 print("TWO PAGES, MEMORY FALLBACK, PROMOTION PASS")
end
for i=1,#arg do
 ui.view.state.page=i
 local n=i+1
 print("start",i)
 local start=clock()
 ui.hinting:onHintPage()
 assert(doc.km_ahead)
 local peak=0
 if i==1 then
  pump()
  require("socket").sleep(3)
  ui.zooming:getZoom(n) -- foreground takes a completed job before polling
 end
 while doc.km_ahead do
  pump()
  if doc.km_ahead and doc.km_ahead.pid then
   local f=io.open("/proc/"..doc.km_ahead.pid.."/smaps","r")
   if f then
    local private=0
    for line in f:lines() do private=private+tonumber(line:match("^Private_%a+:%s+(%d+)") or 0) end
    f:close();peak=math.max(peak,private)
   end
  end
 end
 print("private KiB",peak)
 assert(doc.km_sizes and doc.km_sizes[n],"no pre-render")
 local t=clock()
 local open=doc._document.openPage
 doc._document.openPage=function()error("cache miss")end
 local z=ui.zooming:getZoom(n)
 local tile=doc:renderPage(n,nil,z,0,1,1)
 local elapsed=clock()-t
 doc._document.openPage=open

 ui.hinting:onHintPage()
 assert(not doc.km_ahead,"redundant render")
 local expected=BB.tostring(tile.bb)
 doc.mod_time=tostring(clock())
 local old=clock()
 local normal=doc:renderPage(n,nil,z,0,1,1)
 local normal_ms=(clock()-old)*1000
 assert(expected==BB.tostring(normal.bb),"pixel mismatch")
 print("MATCH",i,math.floor((t-start)*1000),elapsed*1000,normal_ms,tile.size,require("km_image").memory())
 require("km_image").clear(doc)
end
