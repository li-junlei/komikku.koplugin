-- Speculative work never opens a reader or changes progress.
local M={}
local App=require("km_app")
local UI=require("ui/uimanager")

function M.stop(owner)
    local job=owner.km_next
    if not job then return end
    owner.km_next=nil
    UI:unschedule(job.tick)
    local cache=App.cache
    if cache.prefetch_dir==job.dir then cache:stopPrefetch() end
    if cache.next_dir==job.dir then cache.next_dir=nil end
    if job.pid then
        local util=require("ffi/util")
        util.terminateSubProcess(job.pid)
        local function reap()
            if util.isSubProcessDone(job.pid) then os.remove(job.tmp);os.remove(job.tmp..".tmp")
            else UI:scheduleIn(.2,reap) end
        end
        reap()
        UI:allowStandby()
    end
    require("km_ahead").discard(owner.document)
end

function M.plan(owner,page)
    local doc,cache=owner.document,App.cache
    local left=#doc.km_manifest.pages-page
    if left>2 or App.config.comic_continuous==false or doc.km_direction==-1 then
        M.stop(owner)
        return
    end
    local c=owner:adjacent(1)
    if not c or not c.url then M.stop(owner);return end
    local dir=cache:directory(c.url)
    local old=owner.km_next
    if old and old.dir==dir then
        old.left=left
        UI:unschedule(old.tick)
        UI:scheduleIn(.15,old.tick)
        return
    end
    M.stop(owner)
    local job={dir=dir,left=left,tries=0}
    owner.km_next,cache.next_dir=job,dir
    local path=dir.."/chapter.kmk"
    local F=require("km_files")
    local util=require("ffi/util")
    local function later()
        job.tries=job.tries+1
        if job.tries>240 then M.stop(owner) else UI:scheduleIn(.25,job.tick) end
    end
    local function step()
        if not doc.is_open or not owner.chapter or owner.document~=doc then M.stop(owner);return end
        if job.pid then
            if not util.isSubProcessDone(job.pid) then later();return end
            job.pid=nil
            UI:allowStandby()
            if not F.read(path) then os.rename(job.tmp,path) end
            os.remove(job.tmp)
            os.remove(job.tmp..".tmp")
            if not F.read(path) then return end
        end
        if cache.pid or owner.page_wait then later();return end
        if (require("km_image").memory() or 128)<96 then return end
        if not job.manifest then
            if F.read(path) then
                job.manifest=cache:manifest(c.url)
            elseif require("ui/network/manager"):isConnected() then
                job.tmp=dir.."/next-"..tostring(job):gsub("%W","")
                job.pid=util.runInSubProcess(function()
                    -- An unavailable next chapter must not affect the current one.
                    local ok,pages=pcall(require("km_komga").pages,App.config,c.url)
                    if not ok or not pages or #pages==0 then return end
                    local bytes=require("json").encode{address=c.url,pages=pages,
                        title=owner.manga.title.." · "..c.name,manga_key=owner.manga.key,chapter_key=c.key}
                    require("util").makePath(dir)
                    F.write(job.tmp,bytes)
                end,false)
                if job.pid then UI:preventStandby();later() end
                return
            else return end
        end
        if job.left>1 then return end
        if not cache:hasPage(dir,1) then
            if not job.requested and require("ui/network/manager"):isConnected() then
                job.requested=cache:startPages(job.manifest,dir,{1})
                if job.requested then later() end
            end
        elseif job.left==0 then
            if doc.km_ahead then later();return end
            require("km_ahead").preview(owner.ui,doc,path)
        end
    end
    job.tick=function()
        if owner.km_next~=job then return end
        if not pcall(step) then M.stop(owner) end
    end
    UI:scheduleIn(.35,job.tick)
end

return M
