-- One worker at a time. Only the parent touches KOReader's LRU.
local A = {}
local Image = require("km_image")
local ffi = require("ffi")
local C = ffi.C
local capacity = 1800000
local bytes = capacity + 64

local function cleanup(job)
    if job.tmp then os.remove(job.tmp); job.tmp=nil end
    if job.mem then C.munmap(job.mem,bytes); job.mem=nil end
end

local function cancel(job)
    if not job then return end
    local ui=require("ui/uimanager")
    ui:unschedule(job.tick)
    if job.pid then
        local util=require("ffi/util")
        util.terminateSubProcess(job.pid)
        local function reap()
            if not util.isSubProcessDone(job.pid) then ui:scheduleIn(.1,reap);return end
            cleanup(job)
        end
        reap()
    else cleanup(job) end
end

function A.stop(doc)
    local job=doc.km_ahead
    doc.km_ahead=nil
    cancel(job)
end

local function render(ui,doc,job)
    -- Never unlink the parent's djpeg preview from the fork.
    doc.km_preview,doc.km_source,doc.km_pixels=nil,nil,nil
    doc.km_worker=job.tmp
    doc.km_ahead=nil
    local n=job.n
    local native=doc:getNativePageDimensions(n)
    local z=ui.zooming:getZoom(n)
    local rect=doc:transformRect(native,z,0)
    local w,h=rect.w,rect.h
    if w<1 or h<1 or w*h>capacity or w>4096 or h>4096 then return end
    local cache=require("document/doccache")
    local key=doc:getFullPageHash(n,z,0,job.gamma,job.saturation)
    if not cache:willAccept(w*h+512) then return end
    if cache:check(key) then
        local meta=ffi.cast("double*",job.mem)
        meta[3],meta[0]=z,2
        return
    end
    local dc=require("ffi/drawcontext").new()
    dc:setZoom(z)
    if job.gamma~=doc.GAMMA_NO_GAMMA then dc:setGamma(job.gamma) end
    dc:setSaturation(job.saturation)
    dc:setBackgroundCleanup((doc.configurable.background_cleanup or 0)~=0)
    local BB=require("ffi/blitbuffer")
    local bb=BB.new(w,h,BB.TYPE_BB8,ffi.cast("uint8_t*",job.mem)+64,w,w)
    local page=doc._document:openPage(n)
    page:draw(dc,bb,0,0,doc.render_mode)
    page:close()
    local meta=ffi.cast("double*",job.mem)
    meta[1],meta[2],meta[3],meta[4],meta[5]=native.w,native.h,z,w,h
    meta[0]=1
end

local function remember(doc,job,key)
    -- Two references to LRU keys only. Never retain the bitmaps here.
    doc.km_ready=doc.km_ready or {}
    doc.km_ready[job.n%2]={signature=job.signature,key=key}
    return true
end

local function publish(doc,job)
    local meta=ffi.cast("double*",job.mem)
    if meta[0]==0 or (Image.memory() or 0)<112 then return end
    local n,z,w,h=job.n,meta[3],meta[4],meta[5]
    local cache=require("document/doccache")
    local key=doc:getFullPageHash(n,z,0,job.gamma,job.saturation)
    if cache:check(key) then return remember(doc,job,key) end
    if meta[0]~=1 or w<1 or h<1 or w*h>capacity or not cache:willAccept(w*h+512) then return end
    doc.km_sizes=doc.km_sizes or {}
    doc.km_sizes[n]=require("ui/geometry"):new{w=meta[1],h=meta[2]}
    -- Do not call getNativePageDimensions here: that would re-enter take()
    -- and unmap the buffer before the copy.
    local rect=doc:transformRect(doc.km_sizes[n],z,0)
    if rect.w~=w or rect.h~=h then return end
    local BB=require("ffi/blitbuffer")
    local bb=BB.new(w,h,BB.TYPE_BB8)
    local src=ffi.cast("uint8_t*",job.mem)+64
    if bb.stride==w then ffi.copy(bb.data,src,w*h)
    else
        local dst=ffi.cast("uint8_t*",bb.data)
        for y=0,h-1 do ffi.copy(dst+y*bb.stride,src+y*w,w) end
    end
    local tile=require("document/tilecacheitem"):new{
        persistent=false,doc_path=doc.file,created_ts=os.time(),pageno=n,
        excerpt=rect,bb=bb,size=tonumber(bb.stride)*h+512,
    }
    cache:insert(key,tile)
    return remember(doc,job,key)
end

-- Retain at most one completed first page across ReaderUI:switchDocument.
-- The new document supplies its own hash, so different zoom/gamma never hit.
local transfer
function A.discard(doc)
    local job=doc.km_cross
    doc.km_cross=nil
    cancel(job)
end

function A.preview(ui,doc,path)
    local state=ui.view.state
    if doc.km_cross or ffi.os~="Linux" or not ui.zooming or doc.render_color or state.rotation~=0
        or require("km_app").config.comic_ahead==false or (Image.memory() or 0)<200 then return end
    local timer=require("ui/uimanager")
    local util=require("ffi/util")
    require("ffi/posix_h")
    local job={path=path,n=1,gamma=state.gamma,saturation=state.saturation,tries=0,
        background=doc.configurable.background_cleanup or 0,mode=doc.render_mode,tmp=assert(os.tmpname())}
    local ptr=C.mmap(nil,bytes,C.PROT_READ+C.PROT_WRITE,C.MAP_SHARED+C.MAP_ANONYMOUS,-1,0)
    if ptr==ffi.cast("void*",-1) then cleanup(job);return end
    job.mem=ptr
    job.pid=util.runInSubProcess(function()
        -- Only the fork swaps the zoom controller's document.
        local nextdoc=require("km_document"):new{file=path,km_worker=job.tmp}
        nextdoc.configurable.background_cleanup=job.background
        ui.document=nextdoc
        render(ui,nextdoc,job)
    end,false)
    if not job.pid then cleanup(job);return end
    doc.km_cross=job
    job.tick=function()
        if doc.km_cross~=job then return end
        job.tries=job.tries+1
        if util.isSubProcessDone(job.pid) then
            job.pid=nil
            if ffi.cast("double*",ptr)[0]~=1 then A.discard(doc) end
        elseif job.tries>=80 or (Image.memory() or 0)<112 then A.discard(doc)
        else timer:scheduleIn(.1,job.tick) end
    end
    timer:scheduleIn(.1,job.tick)
end

function A.handoff(doc,path)
    local job=doc.km_cross
    if not job or job.path~=path or job.pid then return end
    if transfer then cleanup(transfer) end
    transfer,doc.km_cross=job,nil
    require("ui/uimanager"):scheduleIn(10,function()
        if transfer==job then transfer=nil;cleanup(job) end
    end)
end

function A.adopt(doc)
    local job=transfer
    if not job or job.path~=doc.file then return end
    transfer=nil
    if not doc.render_color and (doc.configurable.background_cleanup or 0)==job.background
        and doc.render_mode==job.mode and require("km_app").config.comic_ahead~=false then
        job.signature=doc:getFullPageHash(1,1,0,job.gamma,job.saturation)
        pcall(publish,doc,job)
    end
    cleanup(job)
end

-- A turn may land between child exit and the next timer poll. Never wait.
function A.take(doc)
    local job=doc.km_ahead
    if job.pid and require("ffi/util").isSubProcessDone(job.pid) then
        job.pid=nil
        if doc:getFullPageHash(job.n,1,0,job.gamma,job.saturation)==job.signature then
            local ok,err=pcall(publish,doc,job)
            if not ok then require("logger").warn("Komikku preview skipped",err) end
        end
    end
    A.stop(doc)
end

function A.schedule(ui,doc)
    if ffi.os~="Linux" or not ui.zooming or ui.document~=doc then return end
    local App=require("km_app")
    local state=ui.view.state
    local old=doc.km_ahead
    if App.config.comic_ahead==false or doc.render_color or state.rotation~=0 then
        A.stop(doc);return
    end
    local direction=doc.km_direction or 1
    local n=state.page+direction
    local function cached(page)
        local ready=doc.km_ready and doc.km_ready[page%2]
        return ready and ready.signature==doc:getFullPageHash(page,1,0,state.gamma,state.saturation)
            and require("document/doccache"):check(ready.key)
    end
    if doc.km_manifest.pages[n] and cached(n) then
        if App.config.comic_ahead_two==false then A.stop(doc);return end
        n=n+direction
    end
    if not doc.km_manifest.pages[n] or doc.km_bad_page==n or cached(n) then A.stop(doc);return end
    if old and old.n==n and old.gamma==state.gamma and old.saturation==state.saturation then return end
    A.stop(doc)
    local timer=require("ui/uimanager")
    local job={n=n,gamma=state.gamma,saturation=state.saturation,tries=0}
    local function signature()
        return doc:getFullPageHash(n,1,0,job.gamma,job.saturation)
    end
    job.signature=signature()
    local function step()
        local distance=(n-ui.view.state.page)*direction
        if not doc.is_open or ui.document~=doc or direction~=(doc.km_direction or 1) or (distance~=1 and
            (distance~=2 or App.config.comic_ahead_two==false or not cached(n-direction)))
            or App.config.comic_ahead==false or signature()~=job.signature then
            A.stop(doc);return
        end
        job.tries=job.tries+1
        if not job.pid then
            if not App.cache:hasPage(doc.km_dir,n) then
                if job.tries<32 and App.cache.pid then timer:scheduleIn(.35,job.tick)
                else A.stop(doc) end
                return
            end
            if (Image.memory() or 0)<(distance==2 and 200 or 160) then A.stop(doc);return end
            local util=require("ffi/util")
            require("ffi/posix_h")
            job.tmp=assert(os.tmpname())
            local ptr=C.mmap(nil,bytes,C.PROT_READ+C.PROT_WRITE,C.MAP_SHARED+C.MAP_ANONYMOUS,-1,0)
            if ptr==ffi.cast("void*",-1) then A.stop(doc);return end
            job.mem=ptr
            job.pid=util.runInSubProcess(function()
                local ok=pcall(render,ui,doc,job)
                if not ok then Image.log("preview skipped",n) end
            end,false)
            if not job.pid then A.stop(doc);return end
            job.tries=0
        elseif require("ffi/util").isSubProcessDone(job.pid) then
            job.pid=nil
            local ready=publish(doc,job)
            A.stop(doc)
            if ready and distance==1 and App.config.comic_ahead_two~=false then
                A.schedule(ui,doc)
            end
            return
        elseif job.tries>=80 or (job.tries%5==0 and (Image.memory() or 0)<112) then
            A.stop(doc);return
        end
        timer:scheduleIn(.1,job.tick)
    end
    job.tick=function()
        if doc.km_ahead~=job then return end
        local ok,err=pcall(step)
        if not ok then
            A.stop(doc)
            require("logger").warn("Komikku preview skipped",err)
        end
    end
    doc.km_ahead=job
    timer:scheduleIn(.35,job.tick)
end
return A
