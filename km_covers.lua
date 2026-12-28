-- One writer per path. A turn can promote an in-flight cover to the visible
-- page without cancelling its HTTP request or racing the same .part file.
local Covers = {}
local ui = require("ui/uimanager")
local util = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local running, current, scheduled = {}, nil, false

local function pump()
    scheduled=false
    local job=current
    if job and job.grid.closed then job=nil;current=nil end
    local active=0
    for path,task in pairs(running) do
        if util.isSubProcessDone(task.pid) then
            running[path]=nil
            os.remove(path..".part")
            if job and not task.stopping then job.wanted[path]=nil end
        else
            if not task.stopping and (not job or not job.wanted[path] or os.time()-task.start>90) then
                task.stopping=true
                util.terminateSubProcess(task.pid)
                if job then job.wanted[path]=nil end
            end
            active=active+1
        end
    end
    if job then
        for _,cover in ipairs(job.queue) do
            if active>=job.limit then break end
            local path=cover.path
            if job.wanted[path] and not running[path] then
                if (lfs.attributes(path,"size") or 0)>0 then
                    job.wanted[path]=nil
                else
                    local pid=util.runInSubProcess(function()
                        pcall(require("km_komga").downloadCover,job.config,cover.manga,path)
                    end,false)
                    if pid then
                        running[path]={pid=pid,start=os.time()}
                        active=active+1
                    else job.wanted[path]=nil end
                end
            end
        end
        if not next(job.wanted) then
            current=nil
            if job.refresh then job.refresh() end
        end
    end
    if not scheduled and (current or next(running)) then
        scheduled=true
        ui:scheduleIn(.15,pump)
    end
end

function Covers.load(grid,missing,config,refresh,online_library)
    local free=require("km_image").memory() or 0
    local limit=online_library and (free>=160 and 3 or free>=96 and 2 or 1) or 1
    local wanted={}
    for _,cover in ipairs(missing) do wanted[cover.path]=true end
    current={grid=grid,queue=missing,config=config,refresh=refresh,wanted=wanted,limit=limit}
    if not scheduled then pump() end
end

return Covers
